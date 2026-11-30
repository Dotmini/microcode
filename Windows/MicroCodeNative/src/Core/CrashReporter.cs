// Port of MicroCode/Services/CrashReporter.swift: persistent crash & error capture.
// Files live in %LOCALAPPDATA%\MicroCode\Logs (the Mac uses ~/Library/Logs/MicroCode):
//   breadcrumbs.log    lifecycle trail (last 250 also kept in memory)
//   errors.log         non-fatal errors (unobserved task exceptions, LogError)
//   Crash-<kind>-<stamp>.log + latest-crash.log   one report per unhandled exception
// Everything written here goes through Redact() first (API keys, bearer tokens, ?key= query values, JWTs).
// Nothing is uploaded: like the Mac, crash logs stay on this PC and the user decides what to share.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;

namespace MicroCode.Core
{
    public static class CrashReporter
    {
        const int RingMax = 250;
        const long MaxLogBytes = 512000;
        const int KeepCrashFiles = 20;
        static readonly object Lock = new object();
        static readonly List<string> Ring = new List<string>();
        static bool _installed;
        static string _dirOverride;

        /// <summary>%LOCALAPPDATA%\MicroCode\Logs, or &lt;data dir&gt;\Logs when --data-dir / --snapshot isolate the session.</summary>
        public static string LogDirectory
        {
            get
            {
                string dir = _dirOverride;
                if (dir == null)
                {
                    string roaming = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MicroCode");
                    bool isolated = !string.Equals(Path.GetFullPath(Defaults.Dir).TrimEnd('\\'), roaming.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
                    dir = isolated ? Path.Combine(Defaults.Dir, "Logs")
                        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MicroCode", "Logs");
                }
                try { Directory.CreateDirectory(dir); } catch (Exception) { }
                return dir;
            }
        }

        /// <summary>Test hook: write logs somewhere else.</summary>
        public static void UseDirectory(string dir) { _dirOverride = dir; }

        public static string BreadcrumbsPath { get { return Path.Combine(LogDirectory, "breadcrumbs.log"); } }
        public static string ErrorsPath { get { return Path.Combine(LogDirectory, "errors.log"); } }
        public static string LatestCrashPath { get { return Path.Combine(LogDirectory, "latest-crash.log"); } }
        /// <summary>Present when the previous run ended in a fatal crash; cleared once the user has been told.</summary>
        static string PendingPath { get { return Path.Combine(LogDirectory, "pending-crash.flag"); } }

        // MARK: - Install

        /// <summary>Hooks AppDomain and TaskScheduler handlers (idempotent). The WPF Dispatcher handler lives in App.cs and calls ReportException.</summary>
        public static void Install()
        {
            lock (Lock)
            {
                if (_installed) return;
                _installed = true;
            }
            Breadcrumb("===== SESSION START " + Timestamp() + " — MicroCode v" + VersionText() + " (" + Environment.OSVersion.VersionString + ", CLR " + Environment.Version + ") =====");
            AppDomain.CurrentDomain.UnhandledException += (s, e) =>
            {
                var ex = e.ExceptionObject as Exception;
                ReportException(ex, e.IsTerminating ? "fatal" : "appdomain", e.IsTerminating, ex == null ? Convert.ToString(e.ExceptionObject) : null);
            };
            TaskScheduler.UnobservedTaskException += (s, e) =>
            {
                LogError("Unobserved task exception: " + (e.Exception == null ? "(null)" : e.Exception.Flatten().ToString()));
                e.SetObserved();
            };
        }

        // MARK: - Breadcrumbs & errors

        /// <summary>Record a lifecycle event. The last breadcrumb before a crash tells where it died. Cheap and safe from any thread.</summary>
        public static void Breadcrumb(string message)
        {
            string entry = "[" + Timestamp() + "] [T" + Thread.CurrentThread.ManagedThreadId + "] " + Redact(message ?? "");
            lock (Lock)
            {
                Ring.Add(entry);
                if (Ring.Count > RingMax) Ring.RemoveRange(0, Ring.Count - RingMax);
                Append(BreadcrumbsPath, entry + Environment.NewLine);
            }
        }

        /// <summary>Record a non-fatal error so there is a continuous error history.</summary>
        public static void LogError(string message)
        {
            string clean = Redact(message ?? "");
            Breadcrumb("ERROR: " + FirstLine(clean));
            lock (Lock) Append(ErrorsPath, "[" + Timestamp() + "] [ERROR] " + clean + Environment.NewLine);
        }

        public static List<string> RecentBreadcrumbs()
        {
            lock (Lock) return new List<string>(Ring);
        }

        // MARK: - Crash reports

        /// <summary>Writes Crash-&lt;kind&gt;-&lt;stamp&gt;.log and latest-crash.log. fatal=true also marks it for the next-launch prompt. Returns the report path (null on failure).</summary>
        public static string ReportException(Exception ex, string kind, bool fatal)
        {
            return ReportException(ex, kind, fatal, null);
        }

        static string ReportException(Exception ex, string kind, bool fatal, string fallbackText)
        {
            try
            {
                string body = BuildReport(ex, kind, fatal, fallbackText);
                string stamp = DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss", System.Globalization.CultureInfo.InvariantCulture);
                string dir = LogDirectory;
                string stamped = Path.Combine(dir, "Crash-" + SafeKind(kind) + "-" + stamp + ".log");
                lock (Lock)
                {
                    Append(stamped, body + Environment.NewLine);
                    File.WriteAllText(LatestCrashPath, body, new UTF8Encoding(false));
                    if (fatal) File.WriteAllText(PendingPath, stamped, new UTF8Encoding(false));
                    Append(ErrorsPath, "[" + Timestamp() + "] [CRASH:" + kind + "] " + (ex == null ? FirstLine(fallbackText ?? "") : Redact(ex.GetType().FullName + ": " + ex.Message)) + Environment.NewLine);
                }
                Prune(dir);
                Breadcrumb("CRASH (" + kind + ") written to " + Path.GetFileName(stamped));
                return stamped;
            }
            catch (Exception) { return null; }
        }

        public static string BuildReport(Exception ex, string kind, bool fatal, string fallbackText)
        {
            var sb = new StringBuilder();
            string rule = new string('═', 64);
            sb.AppendLine(rule);
            sb.AppendLine(fatal ? " UNHANDLED EXCEPTION (fatal)" : " UNHANDLED EXCEPTION (" + kind + ", app kept running)");
            sb.AppendLine(rule);
            sb.AppendLine("Time:    " + Timestamp());
            sb.AppendLine("Version: MicroCode v" + VersionText());
            sb.AppendLine("OS:      " + Environment.OSVersion.VersionString + (Environment.Is64BitOperatingSystem ? " (64-bit)" : " (32-bit)") + ", process " + (Environment.Is64BitProcess ? "x64" : "x86"));
            sb.AppendLine("CLR:     " + Environment.Version);
            sb.AppendLine("Thread:  " + Thread.CurrentThread.ManagedThreadId + (string.IsNullOrEmpty(Thread.CurrentThread.Name) ? "" : " (" + Thread.CurrentThread.Name + ")"));
            sb.AppendLine("Kind:    " + kind);
            if (ex != null)
            {
                sb.AppendLine("Type:    " + ex.GetType().FullName);
                sb.AppendLine("Message: " + ex.Message);
                sb.AppendLine();
                sb.AppendLine("── Exception (with inner exceptions) ──");
                sb.AppendLine(ex.ToString());
            }
            else
            {
                sb.AppendLine();
                sb.AppendLine(fallbackText ?? "(no exception object)");
            }
            sb.AppendLine();
            sb.AppendLine("── Recent breadcrumbs (newest last) ──");
            foreach (var b in RecentBreadcrumbs()) sb.AppendLine(b);
            sb.AppendLine(rule);
            return Redact(sb.ToString());
        }

        public static string LatestCrashText()
        {
            try { return File.Exists(LatestCrashPath) ? File.ReadAllText(LatestCrashPath) : null; } catch (Exception) { return null; }
        }

        public static List<string> CrashLogFiles()
        {
            try
            {
                return new DirectoryInfo(LogDirectory).GetFiles("Crash-*.log").OrderByDescending(f => f.LastWriteTimeUtc).Select(f => f.FullName).ToList();
            }
            catch (Exception) { return new List<string>(); }
        }

        /// <summary>True when the previous run crashed and the user has not been told yet.</summary>
        public static bool HasPendingCrash { get { try { return File.Exists(PendingPath); } catch (Exception) { return false; } } }

        /// <summary>On launch after a fatal crash: say so and offer to open the log (nothing is sent anywhere).</summary>
        public static void OfferPreviousCrash(Window owner)
        {
            if (!HasPendingCrash) return;
            try { File.Delete(PendingPath); } catch (Exception) { }
            if (!File.Exists(LatestCrashPath)) return;
            var r = owner != null
                ? MessageBox.Show(owner, PreviousCrashMessage, "MicroCode", MessageBoxButton.YesNo, MessageBoxImage.Information)
                : MessageBox.Show(PreviousCrashMessage, "MicroCode", MessageBoxButton.YesNo, MessageBoxImage.Information);
            if (r == MessageBoxResult.Yes) OpenLatestCrash();
        }

        const string PreviousCrashMessage = "MicroCode quit unexpectedly last time.\n\nA crash report was saved on this PC (API keys and tokens are removed; nothing was sent anywhere). " +
            "Attaching it to a bug report helps us fix the problem.\n\nOpen the crash report now?";

        // MARK: - Diagnostics menu actions (mirror the Mac "Diagnostics" menu)

        public static void OpenLogFolder() { Shell("explorer.exe", "\"" + LogDirectory + "\""); }
        public static void OpenLatestCrash()
        {
            if (File.Exists(LatestCrashPath)) Shell("notepad.exe", "\"" + LatestCrashPath + "\"");
            else OpenLogFolder();
        }
        public static void OpenBreadcrumbs()
        {
            if (File.Exists(BreadcrumbsPath)) Shell("notepad.exe", "\"" + BreadcrumbsPath + "\"");
            else OpenLogFolder();
        }
        public static void CopyRecentBreadcrumbs()
        {
            try { Clipboard.SetText(string.Join(Environment.NewLine, RecentBreadcrumbs())); } catch (Exception ex) { Debug.WriteLine("breadcrumbs copy: " + ex.Message); }
        }

        // MARK: - Redaction

        static readonly Regex[] SecretPatterns =
        {
            // Bearer <token> anywhere (headers, curl lines, exception messages)
            new Regex(@"(?i)\b(bearer)(\s+)[A-Za-z0-9\-\._~\+/]{8,}=*", RegexOptions.Compiled),
            // ?key= &api_key= &access_token= ... in URLs
            new Regex(@"(?i)([?&](?:key|api[_-]?key|apikey|access[_-]?token|refresh[_-]?token|id[_-]?token|token|code|password|pwd|secret|client[_-]?secret|sig|signature|auth)=)[^&\s""'#<>]+", RegexOptions.Compiled),
            // "apiKey": "...", api_key=..., x-api-key: ..., password: ...
            new Regex(@"(?i)(""?(?:api[_-]?key|x-api-key|x-goog-api-key|anthropic[_-]?api[_-]?key|openai[_-]?api[_-]?key|authorization|password|passwd|secret|client[_-]?secret|access[_-]?token|refresh[_-]?token|id[_-]?token|session[_-]?token|private[_-]?key|x-microcode-token|x-collab-code)""?\s*[:=]\s*""?(?:(?:bearer|basic|token)\s+)?)(?!(?:bearer\s+)?\[REDACTED\])[^""\s,;}&]{4,}", RegexOptions.Compiled),
        };

        static readonly Regex[] TokenPatterns =
        {
            new Regex(@"sk-ant-[A-Za-z0-9\-_]{10,}", RegexOptions.Compiled),
            new Regex(@"\bsk-(?:proj-|svcacct-)?[A-Za-z0-9\-_]{16,}", RegexOptions.Compiled),
            new Regex(@"\bAIza[0-9A-Za-z\-_]{30,}", RegexOptions.Compiled),
            new Regex(@"\bya29\.[0-9A-Za-z\-_]{20,}", RegexOptions.Compiled),
            new Regex(@"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}", RegexOptions.Compiled),
            new Regex(@"\bgithub_pat_[A-Za-z0-9_]{20,}", RegexOptions.Compiled),
            new Regex(@"\bxox[abprs]-[A-Za-z0-9\-]{10,}", RegexOptions.Compiled),
            new Regex(@"\bhf_[A-Za-z0-9]{20,}", RegexOptions.Compiled),
            new Regex(@"\bmci-(?:live|test)-[A-Za-z0-9\-_]{8,}", RegexOptions.Compiled),
            new Regex(@"\bAKIA[0-9A-Z]{16}\b", RegexOptions.Compiled),
            new Regex(@"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}", RegexOptions.Compiled),
        };

        /// <summary>Removes API keys, bearer tokens, URL credentials (?key=, ?access_token=), JWTs and well-known key formats.</summary>
        public static string Redact(string text)
        {
            if (string.IsNullOrEmpty(text)) return text ?? "";
            string s = text;
            try
            {
                s = SecretPatterns[0].Replace(s, "$1$2[REDACTED]");
                s = SecretPatterns[1].Replace(s, "$1[REDACTED]");
                s = SecretPatterns[2].Replace(s, "$1[REDACTED]");
                foreach (var re in TokenPatterns) s = re.Replace(s, "[REDACTED]");
                // user:password@host in URLs
                s = Regex.Replace(s, @"(?i)\b([a-z][a-z0-9+.\-]*://)([^/\s:@]+):([^/\s@]+)@", "$1$2:[REDACTED]@");
            }
            catch (Exception) { }
            return s;
        }

        // MARK: - Helpers

        public static string VersionText()
        {
            string v = MicroCode.BuildInfo.Version + " (" + MicroCode.BuildInfo.Build + ")";
            if (!string.IsNullOrEmpty(MicroCode.BuildInfo.Commit)) v += " " + MicroCode.BuildInfo.Commit;
            return v;
        }

        static string Timestamp() { return DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff", System.Globalization.CultureInfo.InvariantCulture); }

        static string FirstLine(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            int nl = s.IndexOfAny(new[] { '\r', '\n' });
            return nl < 0 ? s : s.Substring(0, nl);
        }

        static string SafeKind(string kind)
        {
            var sb = new StringBuilder();
            foreach (char c in kind ?? "crash") if (char.IsLetterOrDigit(c) || c == '-') sb.Append(c);
            return sb.Length == 0 ? "crash" : sb.ToString();
        }

        /// <summary>Appends with a size cap (truncates at 512 KB like the Mac) and shares the file with other MicroCode processes.</summary>
        static void Append(string path, string text)
        {
            try
            {
                using (var fs = new FileStream(path, FileMode.OpenOrCreate, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete))
                {
                    if (fs.Length > MaxLogBytes) fs.SetLength(0);
                    fs.Seek(0, SeekOrigin.End);
                    var bytes = new UTF8Encoding(false).GetBytes(text);
                    fs.Write(bytes, 0, bytes.Length);
                }
            }
            catch (Exception) { }
        }

        static void Prune(string dir)
        {
            try
            {
                foreach (var f in new DirectoryInfo(dir).GetFiles("Crash-*.log").OrderByDescending(f => f.LastWriteTimeUtc).Skip(KeepCrashFiles))
                    try { f.Delete(); } catch (Exception) { }
            }
            catch (Exception) { }
        }

        static void Shell(string exe, string args)
        {
            try { Process.Start(new ProcessStartInfo(exe, args) { UseShellExecute = true }); }
            catch (Exception ex) { Debug.WriteLine("open log: " + ex.Message); }
        }
    }
}
