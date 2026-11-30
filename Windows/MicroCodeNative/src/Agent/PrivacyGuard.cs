// Port of AgentPrivacyGuard.swift: secret detection, `[REDACTED_SECRET_FOR_PRIVACY]` sanitising for persisted agent
// files, and the reversible session vault — tool output reaches the model with `<VAULT_<TAG>_<n>>` tokens instead of
// raw credentials, and file-editing tool arguments are restored before they touch disk (never for `shell`, where a
// restored command line could send the real secret somewhere).
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace MicroCode.Views
{
    public class PrivacyFinding { public string Rule, Masked; public int Index; }

    public static class AgentPrivacyGuard
    {
        public const string RedactionPlaceholder = "[REDACTED_SECRET_FOR_PRIVACY]";

        class SecretPattern { public string Name; public Regex Re; }

        static SecretPattern P(string name, string pattern, RegexOptions opts) { return new SecretPattern { Name = name, Re = new Regex(pattern, opts) }; }

        static readonly SecretPattern[] Patterns =
        {
            P("JWT", @"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b", RegexOptions.None),
            P("Dotmini Platform Key", @"\bmci-live-[A-Za-z0-9_-]{12,}\b", RegexOptions.None),
            P("OpenAI / Codex API Key", @"\bsk-[A-Za-z0-9_-]{20,}\b", RegexOptions.None),
            P("Anthropic Claude API Key", @"\bsk-ant-[A-Za-z0-9_-]{20,}\b", RegexOptions.None),
            P("Google AI / Gemini API Key", @"\bAIza[0-9A-Za-z_-]{30,}\b", RegexOptions.None),
            P("GitHub Token", @"\b(?:ghp|gho|ghu|ghs|ghr)_[0-9A-Za-z]{30,}\b|\bgithub_pat_[0-9A-Za-z_]{70,}\b", RegexOptions.None),
            P("AWS Access Key", @"\b(?:AKIA|ABIA|ACCA|ASIA)[0-9A-Z]{16}\b", RegexOptions.None),
            P("HTTP Bearer Token", @"\bBearer\s+[A-Za-z0-9\-_\.=]{20,}\b", RegexOptions.IgnoreCase),
            P("Cryptographic Private Key", @"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----", RegexOptions.None),
            P("Database Credential URI", @"\b((?:postgres|postgresql|mysql|mongodb(?:\+srv)?|redis|amqp)://[^:\s@]+):([^@\s]+)@([^\s]+)", RegexOptions.IgnoreCase),
            P("Hardcoded Credential Assignment", "\\b(api[_-]?key|apikey|secret[_-]?key|client[_-]?secret|auth[_-]?token|access[_-]?token|password|passwd|pwd)\\s*[:=]\\s*[\"']([^\"'\\r\\n]{8,})[\"']", RegexOptions.IgnoreCase)
        };

        // ── reversible session vault ───────────────────────────────────────────
        static readonly object VaultLock = new object();
        static readonly Dictionary<string, string> SecretToToken = new Dictionary<string, string>();
        static readonly Dictionary<string, string> TokenToSecret = new Dictionary<string, string>();
        static int _next = 1, _intercepts;

        public static int VaultedSecretCount { get { lock (VaultLock) return SecretToToken.Count; } }
        public static int TotalInterceptCount { get { lock (VaultLock) return _intercepts; } }

        static string Register(string secret, string rule)
        {
            lock (VaultLock)
            {
                _intercepts++;
                string existing;
                if (SecretToToken.TryGetValue(secret, out existing)) return existing;
                string tag = Regex.Replace(rule.ToUpperInvariant(), "[^A-Z0-9]+", "_").Trim('_');
                string token = "<VAULT_" + tag + "_" + (_next++) + ">";
                SecretToToken[secret] = token;
                TokenToSecret[token] = secret;
                return token;
            }
        }

        static bool TargetsGroup2(SecretPattern p) { return p.Name == "Database Credential URI" || p.Name == "Hardcoded Credential Assignment"; }

        /// <summary>Replaces every detected secret with a deterministic session token so the model never sees the raw value.</summary>
        public static string TokenizeAndVault(string text)
        {
            if (string.IsNullOrEmpty(text)) return text;
            string result = text;
            foreach (var p in Patterns)
            {
                var matches = p.Re.Matches(result).Cast<Match>().ToList();
                if (matches.Count == 0) continue;
                var sb = new StringBuilder(result);
                for (int i = matches.Count - 1; i >= 0; i--)
                {
                    var m = matches[i];
                    var g = TargetsGroup2(p) && m.Groups.Count > 2 && m.Groups[2].Success ? (Capture)m.Groups[2] : m;
                    string secret = g.Value;
                    if (secret.StartsWith("<VAULT_") || secret.Contains(RedactionPlaceholder) || secret == "[REDACTED_PASSWORD]") continue;
                    sb.Remove(g.Index, g.Length).Insert(g.Index, Register(secret, p.Name));
                }
                result = sb.ToString();
            }
            return result;
        }

        /// <summary>Restores `&lt;VAULT_…_N&gt;` tokens to the original secrets (file edits only).</summary>
        public static string Detokenize(string text)
        {
            if (string.IsNullOrEmpty(text) || text.IndexOf("<VAULT_", StringComparison.Ordinal) < 0) return text;
            Dictionary<string, string> snap;
            lock (VaultLock) { if (TokenToSecret.Count == 0) return text; snap = new Dictionary<string, string>(TokenToSecret); }
            foreach (var kv in snap) if (text.Contains(kv.Key)) text = text.Replace(kv.Key, kv.Value);
            return text;
        }

        public static Dictionary<string, object> DetokenizeParams(Dictionary<string, object> args)
        {
            lock (VaultLock) { if (TokenToSecret.Count == 0) return args; }
            return (Dictionary<string, object>)Restore(args);
        }

        static object Restore(object v)
        {
            if (v is string) return Detokenize((string)v);
            var d = v as Dictionary<string, object>;
            if (d != null) return d.ToDictionary(kv => kv.Key, kv => Restore(kv.Value));
            if (v is object[]) return ((object[])v).Select(Restore).ToArray();
            if (v is ArrayList) return new ArrayList(((ArrayList)v).Cast<object>().Select(Restore).ToList());
            return v;
        }

        // ── sanitising (persisted files, memory) ──────────────────────────────
        public static string Sanitize(string text)
        {
            if (string.IsNullOrEmpty(text)) return text;
            string r = text;
            foreach (var p in Patterns)
            {
                if (p.Name == "Database Credential URI") r = p.Re.Replace(r, "$1:[REDACTED_PASSWORD]@$3");
                else if (p.Name == "Hardcoded Credential Assignment") r = p.Re.Replace(r, "$1 = \"" + RedactionPlaceholder + "\"");
                else r = p.Re.Replace(r, RedactionPlaceholder);
            }
            return r;
        }

        public static List<PrivacyFinding> Audit(string text)
        {
            var list = new List<PrivacyFinding>();
            if (string.IsNullOrEmpty(text)) return list;
            foreach (var p in Patterns)
                foreach (Match m in p.Re.Matches(text))
                    list.Add(new PrivacyFinding { Rule = p.Name, Index = m.Index, Masked = m.Value.Length > 8 ? m.Value.Substring(0, 4) + "..." + m.Value.Substring(m.Value.Length - 3) : "***" });
            return list;
        }

        /// <summary>safeWrite: writes agent state (task.md, agent.md, plans) only after every secret is redacted.</summary>
        public static bool SafeWrite(string path, string content)
        {
            bool dirty = Audit(content).Count > 0;
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            File.WriteAllText(path, dirty ? Sanitize(content) : content, new UTF8Encoding(false));
            return dirty;
        }
    }
}
