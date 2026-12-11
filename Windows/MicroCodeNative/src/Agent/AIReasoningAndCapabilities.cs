// Port of macOS Sources/MicroCodeAgentKit/AIReasoningAndCapabilities.swift (v2.5.49 / v2.5.50).
// Authoritative Reasoning Effort levels, per-family max output tokens (up to 64K),
// provider-specific thinking/effort payloads, streaming tool-call status formatter,
// and model picker label/tier deduplication.

using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.RegularExpressions;
using MicroCode.Core;

namespace MicroCode.Views
{
    public enum AIReasoningEffort
    {
        Low = 0,
        Medium = 1,
        High = 2,
        Max = 3
    }

    public static class AIReasoning
    {
        public const string DefaultsKey = "aiReasoningEffort";
        public static event Action Changed;

        public static AIReasoningEffort Current
        {
            get { return Parse(Defaults.Str(DefaultsKey, "medium")); }
            set
            {
                Defaults.Set(DefaultsKey, Raw(value));
                var h = Changed;
                if (h != null) { try { h(); } catch { } }
            }
        }

        public static string Raw(AIReasoningEffort e)
        {
            switch (e)
            {
                case AIReasoningEffort.Low: return "low";
                case AIReasoningEffort.High: return "high";
                case AIReasoningEffort.Max: return "max";
                default: return "medium";
            }
        }

        public static string ShortLabel(AIReasoningEffort e)
        {
            switch (e)
            {
                case AIReasoningEffort.Low: return "Low";
                case AIReasoningEffort.High: return "High";
                case AIReasoningEffort.Max: return "Max";
                default: return "Medium";
            }
        }

        public static string Label(AIReasoningEffort e) { return ShortLabel(e); }

        public static bool SupportsReasoningEffort(string model)
        {
            string m = (model ?? "").Trim().ToLowerInvariant();
            if (m.Length == 0) return false;
            return SupportsAnthropicThinking(m) || SupportsAnthropicOutputConfig(m) || SupportsOpenAIReasoningEffort(m) ||
                   InferredFromModelId(m).HasValue || m.Contains("gemini-2.5") || m.Contains("gemini-3") ||
                   m.Contains("gemini-4") || m.Contains("argon") || m.Contains("deepseek-r1") || m.Contains("reasoner") || m.Contains("qwq");
        }

        public static AIReasoningEffort MaxAllowedEffort(string model)
        {
            string m = (model ?? "").Trim().ToLowerInvariant();
            if (m.Contains("opus-4-6") || m.Contains("opus-4.6") || m.Contains("opus-4-7") || m.Contains("opus-5") || m.Contains("claude-5") ||
                m.Contains("codex") || m.Contains("gpt-5.2") || m.Contains("gpt-5.3") || m.Contains("gpt-5.4") || m.Contains("gpt-5.5") ||
                m.Contains("gpt-6") || m.Contains("gpt-reserve") || m.Contains("gemini-3") || m.Contains("gemini-4") || m.Contains("argon") || m == "opus")
                return AIReasoningEffort.Max;
            return AIReasoningEffort.High;
        }

        public static AIReasoningEffort[] AllowedLevels(string model)
        {
            if (MaxAllowedEffort(model) == AIReasoningEffort.Max)
                return new[] { AIReasoningEffort.Low, AIReasoningEffort.Medium, AIReasoningEffort.High, AIReasoningEffort.Max };
            return new[] { AIReasoningEffort.Low, AIReasoningEffort.Medium, AIReasoningEffort.High };
        }

        public static AIReasoningEffort Parse(string raw)
        {
            string s = (raw ?? "").Trim().ToLowerInvariant();
            if (s == "low" || s == "minimal" || s == "min") return AIReasoningEffort.Low;
            if (s == "high") return AIReasoningEffort.High;
            if (s == "max" || s == "xhigh" || s == "extra" || s == "extra_high" || s == "very_high") return AIReasoningEffort.Max;
            return AIReasoningEffort.Medium;
        }

        public static int AnthropicThinkingBudget(AIReasoningEffort e)
        {
            switch (e)
            {
                case AIReasoningEffort.Low: return 2048;
                case AIReasoningEffort.Medium: return 8192;
                case AIReasoningEffort.High: return 20480;
                case AIReasoningEffort.Max: return 32768;
                default: return 8192;
            }
        }

        public static int Gemini25ThinkingBudget(AIReasoningEffort e)
        {
            switch (e)
            {
                case AIReasoningEffort.Low: return 2048;
                case AIReasoningEffort.Medium: return 8192;
                case AIReasoningEffort.High: return 16384;
                case AIReasoningEffort.Max: return 24576;
                default: return 8192;
            }
        }

        /// <summary>Infers effort from tiered model slugs like `gemini-4-argon-high` or `...-xhigh`.</summary>
        public static AIReasoningEffort? InferredFromModelId(string modelId)
        {
            string m = (modelId ?? "").Trim().ToLowerInvariant();
            if (m.Length == 0) return null;
            if (m.EndsWith("-xhigh") || m.EndsWith("-extra") || m.EndsWith("-max")) return AIReasoningEffort.Max;
            if (m.EndsWith("-high")) return AIReasoningEffort.High;
            if (m.EndsWith("-medium") || m.EndsWith("-med")) return AIReasoningEffort.Medium;
            if (m.EndsWith("-low")) return AIReasoningEffort.Low;
            return null;
        }

        /// <summary>Reconciles selected effort with a tiered model ID and syncs Defaults if needed.</summary>
        public static AIReasoningEffort SyncWithModel(string modelId)
        {
            var inferred = InferredFromModelId(modelId);
            if (inferred.HasValue)
            {
                Current = inferred.Value;
                return inferred.Value;
            }
            return Current;
        }

        /// <summary>Resolves a tiered sibling slug (e.g. gemini-4-argon-low/medium/high/xhigh) for the chosen effort.</summary>
        public static string ApplyEffortToTieredSlug(string modelId, AIReasoningEffort effort, IEnumerable<string> availableSlugs)
        {
            if (string.IsNullOrWhiteSpace(modelId)) return modelId;
            string baseSlug = ModelPickerLabelFormatter.UntieredBase(modelId);
            var pool = availableSlugs != null ? availableSlugs.ToList() : new List<string>();
            if (pool.Count == 0) return modelId;
            string[] wantedSuffixes;
            switch (effort)
            {
                case AIReasoningEffort.Low: wantedSuffixes = new[] { "-low" }; break;
                case AIReasoningEffort.Medium: wantedSuffixes = new[] { "-medium", "-med" }; break;
                case AIReasoningEffort.High: wantedSuffixes = new[] { "-high" }; break;
                default: wantedSuffixes = new[] { "-xhigh", "-extra", "-max", "-high" }; break;
            }
            foreach (var suf in wantedSuffixes)
            {
                string cand = baseSlug + suf;
                var hit = pool.FirstOrDefault(p => string.Equals(p, cand, StringComparison.OrdinalIgnoreCase));
                if (hit != null) return hit;
            }
            return modelId;
        }

        public static bool SupportsAnthropicThinking(string model)
        {
            string m = (model ?? "").ToLowerInvariant();
            if (m.Contains("haiku-3") || m.Contains("3-haiku") || m.Contains("claude-3-opus") || m.Contains("claude-3-sonnet")) return false;
            return m.Contains("claude-3-7") || m.Contains("claude-3.7") || m.Contains("claude-sonnet-4") || m.Contains("claude-opus-4") ||
                   m.Contains("claude-haiku-4") || m.Contains("claude-4") || m.Contains("claude-5") || m.Contains("sonnet-4") || m.Contains("opus-4") || m == "opus" || m == "sonnet";
        }

        public static bool SupportsAnthropicOutputConfig(string model)
        {
            string m = (model ?? "").ToLowerInvariant();
            return m.Contains("4-5") || m.Contains("4.5") || m.Contains("4-6") || m.Contains("4.6") || m.Contains("4-7") || m.Contains("4.7") ||
                   m.Contains("claude-5") || m.Contains("opus-5") || m.Contains("sonnet-5") || m == "opus" || m == "sonnet";
        }

        public static string AnthropicOutputConfigEffort(string model, AIReasoningEffort effort)
        {
            string m = (model ?? "").ToLowerInvariant();
            bool supportsMax = m.Contains("opus-4-6") || m.Contains("opus-4.6") || m.Contains("opus-4-7") || m.Contains("opus-5") || m.Contains("claude-5") || m == "opus";
            if (effort == AIReasoningEffort.Max && !supportsMax) return "high";
            return Raw(effort);
        }

        public static bool SupportsOpenAIReasoningEffort(string model)
        {
            string m = (model ?? "").ToLowerInvariant();
            if (m.Contains("o1-mini") || m.Contains("o1-preview") || m.Contains("gpt-4o") || m.Contains("gpt-4.1") || m.Contains("gpt-3.5")) return false;
            return m.StartsWith("o1") || m.StartsWith("o3") || m.StartsWith("o4") || m.Contains("/o1") || m.Contains("/o3") || m.Contains("/o4") ||
                   m.Contains("gpt-5") || m.Contains("gpt-6") || m.Contains("codex") || m.Contains("gpt-reserve") || m.Contains("gpt-oss");
        }

        public static string OpenAIReasoningEffortValue(string model, AIReasoningEffort effort)
        {
            string m = (model ?? "").ToLowerInvariant();
            if (effort == AIReasoningEffort.Max)
            {
                bool supportsXHigh = m.Contains("codex") || m.Contains("gpt-5.2") || m.Contains("gpt-5.3") || m.Contains("gpt-5.4") ||
                                     m.Contains("gpt-5.5") || m.Contains("gpt-6") || m.Contains("gpt-reserve");
                return supportsXHigh ? "xhigh" : "high";
            }
            return Raw(effort);
        }

        public static bool UsesMaxCompletionTokens(string model)
        {
            string m = (model ?? "").ToLowerInvariant();
            return m.StartsWith("o1") || m.StartsWith("o3") || m.StartsWith("o4") || m.Contains("/o1") || m.Contains("/o3") || m.Contains("/o4") ||
                   m.Contains("gpt-5") || m.Contains("gpt-6") || m.Contains("codex");
        }

        public static Dictionary<string, object> BuildGeminiThinkingConfig(string model, AIReasoningEffort effort)
        {
            string m = (model ?? "").ToLowerInvariant();
            // Pre-tiered slugs already encode their thinking level server-side
            if (InferredFromModelId(m).HasValue) return null;
            if (m.Contains("gemini-3") || m.Contains("gemini-4") || m.Contains("argon"))
            {
                string level;
                if (m.Contains("gemini-3.0-pro") || m.Contains("gemini-3-pro"))
                    level = effort == AIReasoningEffort.Low || effort == AIReasoningEffort.Medium ? "LOW" : "HIGH";
                else
                    level = effort == AIReasoningEffort.Low ? "LOW" : (effort == AIReasoningEffort.Medium ? "MEDIUM" : "HIGH");
                return new Dictionary<string, object> { { "thinkingLevel", level }, { "includeThoughts", true } };
            }
            if (m.Contains("gemini-2.5") || m.Contains("thinking"))
            {
                return new Dictionary<string, object> { { "thinkingBudget", Gemini25ThinkingBudget(effort) }, { "includeThoughts", true } };
            }
            return null;
        }
    }

    public static class AIModelCapabilities
    {
        /// <summary>Authoritative per-family output token ceiling matching macOS v2.5.49/v2.5.50 (up to 64K).</summary>
        public static int MaxOutputTokens(string model)
        {
            string m = (model ?? "").Trim().ToLowerInvariant();
            if (m.Contains("claude-opus-4") || m.Contains("claude-sonnet-4") || m.Contains("claude-haiku-4") ||
                m.Contains("claude-4") || m.Contains("claude-5") || m.Contains("claude-3-7") || m.Contains("claude-3.7") || m == "opus" || m == "sonnet")
                return 64000;
            if (m.Contains("gemini-2.5") || m.Contains("gemini-3") || m.Contains("gemini-4") || m.Contains("argon"))
                return 65536;
            if (m.StartsWith("o3") || m.StartsWith("o4") || m.Contains("gpt-5") || m.Contains("gpt-6") || m.Contains("codex"))
                return 65536;
            if (m.Contains("deepseek-r1") || m.Contains("deepseek-reasoner") || m.Contains("deepseek-v4") || m.Contains("deepseek-v3"))
                return 32768;
            if (m.Contains("qwen3") || m.Contains("qwen-2.5") || m.Contains("qwq") || m.Contains("kimi") || m.Contains("glm-4.5") || m.Contains("glm-5"))
                return 32768;
            if (m.Contains("claude-3-5") || m.Contains("claude-3.5") || m.Contains("claude-3"))
                return 8192;
            return 16384;
        }
    }

    /// <summary>
    /// Port of macOS AIStreamingToolFormatter: produces live progress labels while tool_calls /
    /// input_json_delta are still streaming (e.g. "Writing App.tsx (4.2 KB) · #2…").
    /// </summary>
    public static class AIStreamingToolFormatter
    {
        static readonly Regex PartialStringFieldRe = new Regex("\"([^\"]+)\"\\s*:\\s*\"([^\"]{1,160})", RegexOptions.Compiled);

        public static string StatusLabel(string toolName, string partialArgsJson, int callIndex)
        {
            string name = (toolName ?? "tool").Trim();
            int bytes = string.IsNullOrEmpty(partialArgsJson) ? 0 : System.Text.Encoding.UTF8.GetByteCount(partialArgsJson);
            string target = ExtractHint(partialArgsJson);
            string verb;
            switch (name)
            {
                case "file_write": verb = "Writing"; break;
                case "replace_in_file":
                case "multi_replace_in_file":
                case "patch_file":
                case "apply_patch": verb = "Editing"; break;
                case "file_read":
                case "multi_file_read": verb = "Reading"; break;
                case "grep_search":
                case "file_search":
                case "codebase_search": verb = "Searching"; break;
                case "shell": verb = "Preparing command"; break;
                case "export_pdf": verb = "Generating PDF"; break;
                case "export_docx": verb = "Generating DOCX"; break;
                case "create_plan":
                case "agent_plan": verb = "Planning"; break;
                default: verb = "Calling " + name; break;
            }
            string sizeStr = bytes >= 1024 ? (" (" + (bytes / 1024.0).ToString("0.0", CultureInfo.InvariantCulture) + " KB)") : "";
            string idxStr = callIndex > 0 ? (" · #" + (callIndex + 1)) : "";
            if (!string.IsNullOrEmpty(target))
                return verb + " " + target + sizeStr + idxStr + "…";
            return verb + sizeStr + idxStr + "…";
        }

        static string ExtractHint(string json)
        {
            if (string.IsNullOrEmpty(json)) return "";
            string[] keys = { "path", "file_path", "output_path", "target", "command", "query", "pattern", "title", "url", "action" };
            foreach (Match m in PartialStringFieldRe.Matches(json))
            {
                string k = m.Groups[1].Value;
                for (int i = 0; i < keys.Length; i++)
                {
                    if (string.Equals(k, keys[i], StringComparison.OrdinalIgnoreCase))
                    {
                        string v = m.Groups[2].Value.Replace("\\\\", "\\").Replace("\\\"", "\"");
                        if (k == "path" || k == "file_path" || k == "output_path")
                        {
                            int slash = Math.Max(v.LastIndexOf('/'), v.LastIndexOf('\\'));
                            if (slash >= 0 && slash + 1 < v.Length) v = v.Substring(slash + 1);
                        }
                        return v.Length > 42 ? v.Substring(0, 39) + "…" : v;
                    }
                }
            }
            return "";
        }
    }

    /// <summary>Port of macOS ModelPickerLabelFormatter: strips noisy badges and deduplicates effort-tiered slugs.</summary>
    public static class ModelPickerLabelFormatter
    {
        static readonly Regex TierSuffixRe = new Regex(@"-(?:xhigh|extra|max|high|medium|med|low)$", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex LabelTierRe = new Regex(@"\s*\(?(?:XHigh|Extra High|Extra|High|Medium|Med|Low)\)?$", RegexOptions.Compiled | RegexOptions.IgnoreCase);

        public static string UntieredBase(string modelId)
        {
            return TierSuffixRe.Replace((modelId ?? "").Trim(), "");
        }

        public static string CleanLabel(string displayName, string modelId)
        {
            string s = !string.IsNullOrWhiteSpace(displayName) ? displayName.Trim() : (modelId ?? "").Trim();
            s = s.Replace("★", "").Replace("✨", "").Trim();
            s = LabelTierRe.Replace(s, "").Trim();
            return s.Length > 0 ? s : (modelId ?? "");
        }

        /// <summary>Formats badge + model label cleanly without duplicating provider brand tokens (e.g. "Subscription · Codex" + "Codex GPT-5.4").</summary>
        public static string CompactBadgeLabel(string badgeTitle, string modelDisplayName)
        {
            string b = (badgeTitle ?? "").Trim();
            string m = CleanLabel(modelDisplayName, modelDisplayName);
            if (b.Length == 0) return m;
            if (m.Length == 0) return b;
            if (m.IndexOf(b, StringComparison.OrdinalIgnoreCase) >= 0) return m;
            int sep = b.LastIndexOf('·');
            if (sep >= 0 && sep + 1 < b.Length)
            {
                string tail = b.Substring(sep + 1).Trim();
                string head = b.Substring(0, sep).Trim();
                if (tail.Length > 1 && m.IndexOf(tail, StringComparison.OrdinalIgnoreCase) >= 0)
                    return head.Length > 0 ? (head + " · " + m) : m;
            }
            return b + " · " + m;
        }
    }
}
