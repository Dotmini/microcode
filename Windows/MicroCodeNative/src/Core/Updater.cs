// Auto-update from GitHub Releases (Dotmini/microcode, releases/latest).
//   - automatic check at most once a day (release builds only; "dev" builds check on demand), plus Help > Check for Updates
//   - shows the release notes; downloads the installer only after the user clicks Update
//   - verifies the download's SHA-256 against SHA256SUMS-windows.txt from the same release before running it
//   - never installs without consent; the installer upgrades in place (same Inno Setup AppId)
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace MicroCode.Core
{
    public class ReleaseInfo
    {
        public string Tag, Version, Name, Notes, HtmlUrl, PublishedAt;
        public bool Prerelease, Draft;
        public string InstallerUrl, ChecksumsUrl;
        public long InstallerSize;
    }

    public static class Updater
    {
        public const string DefaultRepo = "Dotmini/microcode";
        public const string InstallerAssetName = "Dotmini_MicroCode_Windows_x64_Setup.exe";
        public const string PortableAssetName = "Dotmini_MicroCode_Windows_x64.zip";
        public const string ChecksumAssetName = "SHA256SUMS-windows.txt";
        const string KeyAuto = "updates.autoCheck", KeyLast = "updates.lastCheckUnix", KeySkip = "updates.skipVersion";
        static readonly TimeSpan CheckInterval = TimeSpan.FromHours(24);
        static HttpClient _http;
        static int _checking;

        /// <summary>The GitHub repository releases are read from (override with the "updates.repo" setting, e.g. for a fork).</summary>
        public static string Repo { get { var r = Defaults.Str("updates.repo", null); return string.IsNullOrWhiteSpace(r) ? DefaultRepo : r.Trim().Trim('/'); } }
        public static string LatestApiUrl { get { return "https://api.github.com/repos/" + Repo + "/releases/latest"; } }
        public static string ReleasesPageUrl { get { return "https://github.com/" + Repo + "/releases/latest"; } }

        public static bool AutoCheckEnabled
        {
            get { return Defaults.Bool(KeyAuto, true); }
            set { Defaults.Set(KeyAuto, value); Defaults.Flush(); }
        }

        public static string CurrentVersion { get { return MicroCode.BuildInfo.Version; } }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern int GetCurrentPackageFullName(ref int packageFullNameLength, StringBuilder packageFullName);

        static bool? _isStorePackaged;

        /// <summary>True when running inside a Microsoft Store / MSIX package identity (Windows 10/11).
        /// Per Microsoft Store Policy 10.2.7, packaged builds defer updates to Microsoft Store instead of self-downloading installers.</summary>
        public static bool IsStorePackaged
        {
            get
            {
                if (_isStorePackaged.HasValue) return _isStorePackaged.Value;
                bool packaged = false;
                try
                {
                    int len = 0;
                    int rc = GetCurrentPackageFullName(ref len, null);
                    // ERROR_INSUFFICIENT_BUFFER (122) or ERROR_SUCCESS (0) means this process has an MSIX/Store package identity.
                    // APPMODEL_ERROR_NO_PACKAGE (15700) means classic unpackaged desktop execution.
                    packaged = (rc == 122 || rc == 0);
                }
                catch { packaged = false; }
                _isStorePackaged = packaged;
                return packaged;
            }
        }

        static HttpClient Http
        {
            get
            {
                if (_http == null)
                {
                    var h = new HttpClient(new HttpClientHandler { AutomaticDecompression = System.Net.DecompressionMethods.GZip | System.Net.DecompressionMethods.Deflate });
                    h.Timeout = TimeSpan.FromMinutes(10);
                    // GitHub's API rejects requests without a User-Agent
                    h.DefaultRequestHeaders.UserAgent.ParseAdd("MicroCode-Windows-Updater/" + SafeUaVersion());
                    _http = h;
                }
                return _http;
            }
        }

        static string SafeUaVersion()
        {
            var sb = new StringBuilder();
            foreach (char c in CurrentVersion) if (char.IsLetterOrDigit(c) || c == '.' || c == '-') sb.Append(c);
            return sb.Length == 0 ? "0" : sb.ToString();
        }

        // MARK: - Versions

        /// <summary>Parses "v2.5.47", "2.5.47-beta.1" into numeric parts plus a pre-release suffix. False for "dev", "dev-12", "".</summary>
        public static bool TryParseVersion(string v, out int[] parts, out string pre)
        {
            parts = null; pre = null;
            if (string.IsNullOrWhiteSpace(v)) return false;
            string s = v.Trim();
            if (s.StartsWith("v", StringComparison.OrdinalIgnoreCase)) s = s.Substring(1);
            int plus = s.IndexOf('+');
            if (plus >= 0) s = s.Substring(0, plus);
            int dash = s.IndexOf('-');
            if (dash >= 0) { pre = s.Substring(dash + 1); s = s.Substring(0, dash); }
            var bits = s.Split('.');
            if (bits.Length < 1 || bits.Length > 4) return false;
            var list = new List<int>();
            foreach (var b in bits)
            {
                int n;
                if (!int.TryParse(b, NumberStyles.None, CultureInfo.InvariantCulture, out n)) return false;
                list.Add(n);
            }
            while (list.Count < 4) list.Add(0);
            parts = list.ToArray();
            return true;
        }

        /// <summary>Semver-style compare: numbers first, then a release beats a pre-release of the same numbers. Unparseable sorts lowest.</summary>
        public static int CompareVersions(string a, string b)
        {
            int[] pa, pb; string ra, rb;
            bool oka = TryParseVersion(a, out pa, out ra), okb = TryParseVersion(b, out pb, out rb);
            if (!oka || !okb) return oka == okb ? 0 : (oka ? 1 : -1);
            for (int i = 0; i < 4; i++) if (pa[i] != pb[i]) return pa[i].CompareTo(pb[i]);
            bool preA = !string.IsNullOrEmpty(ra), preB = !string.IsNullOrEmpty(rb);
            if (preA != preB) return preA ? -1 : 1;
            if (!preA) return 0;
            return string.Compare(ra, rb, StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>True when the release is newer than this build. Development builds ("dev", "dev-123") treat every release as newer.</summary>
        public static bool IsNewer(string latest, string current)
        {
            int[] p; string pre;
            if (!TryParseVersion(latest, out p, out pre)) return false;
            if (!TryParseVersion(current, out p, out pre)) return true;
            return CompareVersions(latest, current) > 0;
        }

        public static bool IsDevBuild { get { int[] p; string pre; return !TryParseVersion(CurrentVersion, out p, out pre); } }

        // MARK: - Release metadata

        public static ReleaseInfo ParseRelease(string json)
        {
            var o = new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.Deserialize<Dictionary<string, object>>(json);
            if (o == null) throw new InvalidDataException("Empty release response.");
            var r = new ReleaseInfo
            {
                Tag = S(o, "tag_name"), Name = S(o, "name"), Notes = S(o, "body"), HtmlUrl = S(o, "html_url"), PublishedAt = S(o, "published_at"),
                Prerelease = B(o, "prerelease"), Draft = B(o, "draft")
            };
            if (string.IsNullOrEmpty(r.Tag)) throw new InvalidDataException("Release has no tag.");
            r.Version = r.Tag.StartsWith("v", StringComparison.OrdinalIgnoreCase) ? r.Tag.Substring(1) : r.Tag;
            object av;
            var assets = o.TryGetValue("assets", out av) ? av as System.Collections.ArrayList : null;
            if (assets != null)
                foreach (var item in assets)
                {
                    var a = item as Dictionary<string, object>;
                    if (a == null) continue;
                    string name = S(a, "name"), url = S(a, "browser_download_url");
                    if (string.IsNullOrEmpty(url) || !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) continue;
                    if (string.Equals(name, InstallerAssetName, StringComparison.OrdinalIgnoreCase))
                    {
                        r.InstallerUrl = url;
                        long size; if (long.TryParse(S(a, "size") ?? "", NumberStyles.Integer, CultureInfo.InvariantCulture, out size)) r.InstallerSize = size;
                    }
                    else if (string.Equals(name, ChecksumAssetName, StringComparison.OrdinalIgnoreCase)) r.ChecksumsUrl = url;
                }
            return r;
        }

        static string S(Dictionary<string, object> o, string k)
        {
            object v;
            return o != null && o.TryGetValue(k, out v) && v != null && !(v is Dictionary<string, object>) && !(v is System.Collections.ArrayList) ? Convert.ToString(v, CultureInfo.InvariantCulture) : null;
        }

        static bool B(Dictionary<string, object> o, string k) { object v; return o != null && o.TryGetValue(k, out v) && v is bool && (bool)v; }

        /// <summary>Reads "&lt;sha256&gt;  &lt;file&gt;" (or "&lt;sha256&gt; *&lt;file&gt;") lines; returns the lower-case hash for fileName, or null.</summary>
        public static string ParseChecksum(string sums, string fileName)
        {
            if (string.IsNullOrEmpty(sums) || string.IsNullOrEmpty(fileName)) return null;
            foreach (var raw in sums.Split('\n'))
            {
                string line = raw.Trim().TrimStart('﻿');
                if (line.Length < 66) continue;
                string hash = line.Substring(0, 64);
                if (!hash.All(Uri.IsHexDigit)) continue;
                string name = line.Substring(64).Trim().TrimStart('*').Trim();
                int slash = Math.Max(name.LastIndexOf('/'), name.LastIndexOf('\\'));
                if (slash >= 0) name = name.Substring(slash + 1);
                if (string.Equals(name, fileName, StringComparison.OrdinalIgnoreCase)) return hash.ToLowerInvariant();
            }
            return null;
        }

        public static string Sha256File(string path)
        {
            using (var sha = SHA256.Create())
            using (var fs = File.OpenRead(path))
            {
                var h = sha.ComputeHash(fs);
                var sb = new StringBuilder(64);
                foreach (var b in h) sb.Append(b.ToString("x2", CultureInfo.InvariantCulture));
                return sb.ToString();
            }
        }

        // MARK: - Network

        /// <summary>GET releases/latest with a 20 s timeout and one jittered retry on transient failures.</summary>
        public static async Task<ReleaseInfo> FetchLatest(CancellationToken ct)
        {
            Exception last = null;
            var rnd = new Random();
            for (int attempt = 0; attempt < 2; attempt++)
            {
                if (attempt > 0) await Task.Delay(1500 + rnd.Next(1500), ct);
                using (var cts = CancellationTokenSource.CreateLinkedTokenSource(ct))
                {
                    cts.CancelAfter(TimeSpan.FromSeconds(20));
                    try
                    {
                        var req = new HttpRequestMessage(HttpMethod.Get, LatestApiUrl);
                        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));
                        using (var resp = await Http.SendAsync(req, cts.Token))
                        {
                            string body = await resp.Content.ReadAsStringAsync();
                            if ((int)resp.StatusCode == 404) throw new InvalidOperationException("No published release found.");
                            if (!resp.IsSuccessStatusCode)
                            {
                                var bad = new InvalidOperationException("GitHub returned " + (int)resp.StatusCode + " " + resp.ReasonPhrase + ((int)resp.StatusCode == 403 ? " (rate limited; try again later)" : ""));
                                if ((int)resp.StatusCode >= 500 || (int)resp.StatusCode == 429) { last = bad; continue; }
                                throw bad;
                            }
                            return ParseRelease(body);
                        }
                    }
                    catch (OperationCanceledException) { if (ct.IsCancellationRequested) throw; last = new TimeoutException("Timed out contacting GitHub."); }
                    catch (HttpRequestException ex) { last = ex; }
                }
            }
            throw last ?? new HttpRequestException("Update check failed.");
        }

        public static string DownloadDirectory
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MicroCode", "Updates"); }
        }

        /// <summary>Downloads the installer, then checks it against SHA256SUMS-windows.txt from the same release. Throws (and deletes the file) on any mismatch.</summary>
        public static async Task<string> DownloadAndVerify(ReleaseInfo r, Action<long, long> progress, CancellationToken ct)
        {
            if (r == null || string.IsNullOrEmpty(r.InstallerUrl)) throw new InvalidOperationException("This release has no Windows installer (" + InstallerAssetName + ").");
            if (string.IsNullOrEmpty(r.ChecksumsUrl)) throw new InvalidOperationException("This release has no " + ChecksumAssetName + ", so the download cannot be verified.");
            string sums;
            using (var cts = CancellationTokenSource.CreateLinkedTokenSource(ct))
            {
                cts.CancelAfter(TimeSpan.FromSeconds(30));
                using (var resp = await Http.GetAsync(r.ChecksumsUrl, cts.Token))
                {
                    resp.EnsureSuccessStatusCode();
                    sums = await resp.Content.ReadAsStringAsync();
                }
            }
            string expected = ParseChecksum(sums, InstallerAssetName);
            if (expected == null) throw new InvalidDataException(ChecksumAssetName + " does not list " + InstallerAssetName + ".");

            string dir = Path.Combine(DownloadDirectory, SafeName(r.Version));
            Directory.CreateDirectory(dir);
            string final = Path.Combine(dir, InstallerAssetName);
            string partial = final + ".partial";
            try
            {
                if (File.Exists(partial)) File.Delete(partial);
                using (var resp = await Http.GetAsync(r.InstallerUrl, HttpCompletionOption.ResponseHeadersRead, ct))
                {
                    resp.EnsureSuccessStatusCode();
                    long total = resp.Content.Headers.ContentLength ?? r.InstallerSize;
                    using (var src = await resp.Content.ReadAsStreamAsync())
                    using (var dst = new FileStream(partial, FileMode.Create, FileAccess.Write, FileShare.None))
                    {
                        var buf = new byte[81920];
                        long done = 0;
                        int n;
                        while ((n = await src.ReadAsync(buf, 0, buf.Length, ct)) > 0)
                        {
                            await dst.WriteAsync(buf, 0, n, ct);
                            done += n;
                            if (progress != null) progress(done, total);
                        }
                    }
                }
                string actual = Sha256File(partial);
                if (!string.Equals(actual, expected, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Checksum mismatch: the downloaded installer does not match " + ChecksumAssetName + ". It was deleted and not run.");
                if (File.Exists(final)) File.Delete(final);
                File.Move(partial, final);
                CrashReporter.Breadcrumb("update: downloaded and verified " + InstallerAssetName + " " + r.Version + " sha256=" + actual);
                return final;
            }
            catch
            {
                try { if (File.Exists(partial)) File.Delete(partial); } catch (Exception) { }
                throw;
            }
        }

        static string SafeName(string s)
        {
            var sb = new StringBuilder();
            foreach (char c in s ?? "") if (char.IsLetterOrDigit(c) || c == '.' || c == '-' || c == '_') sb.Append(c);
            return sb.Length == 0 ? "latest" : sb.ToString();
        }

        /// <summary>Re-checks the hash right before launch (the file sat on disk while the user decided), then starts the installer and closes MicroCode.</summary>
        public static void RunInstaller(string path, string expectedSha)
        {
            if (!File.Exists(path)) throw new FileNotFoundException("Installer not found.", path);
            if (!string.IsNullOrEmpty(expectedSha) && !string.Equals(Sha256File(path), expectedSha, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("The installer changed on disk after it was verified; it was not run.");
            // /update=1 makes the installer start MicroCode again when it finishes (see installer\MicroCode.iss)
            Process.Start(new ProcessStartInfo(path, "/SILENT /SP- /NORESTART /CLOSEAPPLICATIONS /update=1") { UseShellExecute = true });
            CrashReporter.Breadcrumb("update: started installer " + path);
            var app = Application.Current;
            if (app != null && app.MainWindow != null)
            {
                var mw = app.MainWindow as MicroCode.Views.MainWindow;
                if (mw != null) mw.ForceQuitForUpdate();
                else app.MainWindow.Close();
            }
        }

        // MARK: - Entry points

        /// <summary>Called once the main window is up: a quiet check if the last one was more than a day ago (release builds only).</summary>
        public static void ScheduleAutomaticCheck()
        {
            if (IsStorePackaged || !AutoCheckEnabled || IsDevBuild) return;
            double last = Defaults.Num(KeyLast, 0);
            double now = (DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
            if (last > 0 && now - last < CheckInterval.TotalSeconds && now >= last) return;
            var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(25) };
            timer.Tick += delegate { timer.Stop(); var _ = Check(false); };
            timer.Start();
        }

        /// <summary>Help > Check for Updates (interactive=true) or the daily background check (interactive=false: silent unless an update exists).</summary>
        public static async Task Check(bool interactive)
        {
            if (IsStorePackaged)
            {
                if (interactive)
                {
                    var res = Msg("MicroCode (" + CurrentVersion + ") is installed via Microsoft Store and receives automatic updates through the Store.\n\nOpen Microsoft Store Updates now?", "Check for Updates", MessageBoxButton.YesNo, MessageBoxImage.Information);
                    if (res == MessageBoxResult.Yes) OpenUrl("ms-windows-store://downloadsandupdates");
                }
                return;
            }
            if (Interlocked.Exchange(ref _checking, 1) == 1) return;
            try
            {
                ReleaseInfo r = null;
                Exception err = null;
                try { r = await FetchLatest(CancellationToken.None); }
                catch (Exception ex) { err = ex; }
                Defaults.Set(KeyLast, (DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds);
                Defaults.Flush();
                if (err != null)
                {
                    CrashReporter.Breadcrumb("update check failed: " + err.Message);
                    if (interactive)
                    {
                        var res = Msg("Could not check for updates.\n\n" + err.Message + "\n\nOpen the releases page in your browser instead?", "Check for Updates", MessageBoxButton.YesNo, MessageBoxImage.Warning);
                        if (res == MessageBoxResult.Yes) OpenUrl(ReleasesPageUrl);
                    }
                    return;
                }
                CrashReporter.Breadcrumb("update check: latest " + r.Tag + ", running " + CurrentVersion);
                bool newer = !r.Draft && !r.Prerelease && IsNewer(r.Version, CurrentVersion);
                if (!newer)
                {
                    if (interactive)
                        Msg("You're up to date.\n\nMicroCode " + CurrentVersion + " is running; the latest release is " + r.Version + ".", "Check for Updates", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }
                if (!interactive && string.Equals(Defaults.Str(KeySkip, null), r.Version, StringComparison.OrdinalIgnoreCase)) return;
                new UpdateWindow(r).ShowWindow();
            }
            finally { Interlocked.Exchange(ref _checking, 0); }
        }

        internal static void SkipVersion(string v) { Defaults.Set(KeySkip, v); Defaults.Flush(); }

        static MessageBoxResult Msg(string text, string caption, MessageBoxButton buttons, MessageBoxImage icon)
        {
            var app = Application.Current;
            var owner = app == null ? null : app.MainWindow;
            return owner != null && owner.IsLoaded ? MessageBox.Show(owner, text, caption, buttons, icon) : MessageBox.Show(text, caption, buttons, icon);
        }

        internal static void OpenUrl(string url)
        {
            try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch (Exception ex) { Debug.WriteLine("open url: " + ex.Message); }
        }

        /// <summary>True when this exe runs from the per-user install folder (not a portable copy).</summary>
        public static bool IsInstalledCopy
        {
            get
            {
                try
                {
                    string exe = Process.GetCurrentProcess().MainModule.FileName;
                    string programs = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs");
                    return exe.StartsWith(programs, StringComparison.OrdinalIgnoreCase);
                }
                catch (Exception) { return false; }
            }
        }
    }

    /// <summary>"A new version is available": release notes, Skip / Later / Update. Downloads only after Update is clicked.</summary>
    public class UpdateWindow : Window
    {
        readonly ReleaseInfo _r;
        readonly TextBlock _status;
        readonly ProgressBar _progress;
        readonly Button _update, _later, _skip;
        CancellationTokenSource _cts;
        string _downloaded, _sha;

        public UpdateWindow(ReleaseInfo r)
        {
            _r = r;
            var t = Theme.Current;
            Title = "Software Update";
            Width = 600; Height = 520; MinWidth = 440; MinHeight = 360;
            WindowStartupLocation = WindowStartupLocation.CenterOwner;
            Background = t.WorkspaceBackground;
            System.Windows.Automation.AutomationProperties.SetName(this, "Software Update");
            var app = Application.Current;
            if (app != null && app.MainWindow != null && app.MainWindow != this && app.MainWindow.IsLoaded) Owner = app.MainWindow;
            ShowInTaskbar = Owner == null;
            SourceInitialized += delegate { Native.StyleWindow(this, t.IsDark); };

            var root = new Grid { Margin = new Thickness(20) };
            for (int i = 0; i < 6; i++) root.RowDefinitions.Add(new RowDefinition { Height = i == 2 ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });

            var head = new TextBlock { Text = "A new version of MicroCode is available", FontSize = 17, FontWeight = FontWeights.SemiBold, Foreground = t.Primary, TextWrapping = TextWrapping.Wrap };
            Grid.SetRow(head, 0); root.Children.Add(head);
            string sub = "MicroCode " + r.Version + " is available — you have " + Updater.CurrentVersion + (Updater.IsDevBuild ? " (development build)" : "") + ".";
            if (!string.IsNullOrEmpty(r.PublishedAt) && r.PublishedAt.Length >= 10) sub += " Released " + r.PublishedAt.Substring(0, 10) + ".";
            if (!Updater.IsInstalledCopy) sub += "\nThis copy is portable; the installer puts MicroCode in your user Programs folder (no admin needed).";
            var subT = new TextBlock { Text = sub, FontSize = 12.5, Foreground = t.Secondary, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 12) };
            Grid.SetRow(subT, 1); root.Children.Add(subT);

            var notes = new TextBox
            {
                Text = string.IsNullOrWhiteSpace(r.Notes) ? "(No release notes.)" : r.Notes.Replace("\r\n", "\n").Replace("\n", "\r\n"),
                IsReadOnly = true, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto, FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 12,
                Background = t.PanelBackground, Foreground = t.Primary, BorderBrush = t.Separator, Padding = new Thickness(8)
            };
            System.Windows.Automation.AutomationProperties.SetName(notes, "Release notes");
            Grid.SetRow(notes, 2); root.Children.Add(notes);

            _progress = new ProgressBar { Height = 6, Minimum = 0, Maximum = 1, Margin = new Thickness(0, 12, 0, 0), Visibility = Visibility.Collapsed };
            System.Windows.Automation.AutomationProperties.SetName(_progress, "Download progress");
            Grid.SetRow(_progress, 3); root.Children.Add(_progress);
            _status = new TextBlock { FontSize = 12, Foreground = t.Secondary, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 0),
                Text = "Nothing is downloaded until you click Update. The installer is checked against " + Updater.ChecksumAssetName + " before it runs." };
            Grid.SetRow(_status, 4); root.Children.Add(_status);

            var bar = new DockPanel { Margin = new Thickness(0, 14, 0, 0), LastChildFill = false };
            var auto = new CheckBox { Content = "Check for updates automatically", IsChecked = Updater.AutoCheckEnabled, Foreground = t.Secondary, VerticalAlignment = VerticalAlignment.Center };
            auto.Checked += delegate { Updater.AutoCheckEnabled = true; };
            auto.Unchecked += delegate { Updater.AutoCheckEnabled = false; };
            DockPanel.SetDock(auto, Dock.Left); bar.Children.Add(auto);
            _update = new Button { Content = "Update", IsDefault = true, MinWidth = 96, Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(8, 0, 0, 0) };
            _later = new Button { Content = "Remind Me Later", IsCancel = true, MinWidth = 96, Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(8, 0, 0, 0) };
            _skip = new Button { Content = "Skip This Version", MinWidth = 96, Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(8, 0, 0, 0) };
            foreach (var b in new[] { _update, _later, _skip }) { DockPanel.SetDock(b, Dock.Right); bar.Children.Add(b); }
            if (string.IsNullOrEmpty(r.InstallerUrl))
            {
                _update.Content = "Open Download Page";
                _status.Text = "This release has no Windows installer attached; open the release page to download it.";
            }
            _update.Click += delegate { OnUpdate(); };
            _later.Click += delegate { Close(); };
            _skip.Click += delegate { Updater.SkipVersion(r.Version); Close(); };
            Grid.SetRow(bar, 5); root.Children.Add(bar);
            Content = root;
            Closed += delegate { if (_cts != null) _cts.Cancel(); };
        }

        public void ShowWindow()
        {
            Show();
            Activate();
        }

        async void OnUpdate()
        {
            if (string.IsNullOrEmpty(_r.InstallerUrl)) { Updater.OpenUrl(string.IsNullOrEmpty(_r.HtmlUrl) ? Updater.ReleasesPageUrl : _r.HtmlUrl); Close(); return; }
            if (_downloaded != null) { Install(); return; }
            _update.IsEnabled = false; _skip.IsEnabled = false;
            _later.Content = "Cancel";
            _progress.Visibility = Visibility.Visible;
            _progress.IsIndeterminate = true;
            _status.Text = "Downloading " + Updater.InstallerAssetName + "…";
            _cts = new CancellationTokenSource();
            var ui = Dispatcher;
            try
            {
                _downloaded = await Task.Run(() => Updater.DownloadAndVerify(_r, (done, total) =>
                {
                    ui.BeginInvoke(new Action(() =>
                    {
                        if (total > 0) { _progress.IsIndeterminate = false; _progress.Value = Math.Min(1.0, (double)done / total); }
                        _status.Text = "Downloading… " + (done / 1048576.0).ToString("0.0", CultureInfo.InvariantCulture) + " MB" + (total > 0 ? " of " + (total / 1048576.0).ToString("0.0", CultureInfo.InvariantCulture) + " MB" : "");
                    }));
                }, _cts.Token));
                _sha = Updater.Sha256File(_downloaded);
                _progress.IsIndeterminate = false; _progress.Value = 1;
                _status.Text = "Downloaded and verified (SHA-256 " + _sha.Substring(0, 16) + "…). Click Install to close MicroCode and run the installer.";
                _update.Content = "Install and Restart";
                _update.IsEnabled = true;
                _later.Content = "Later";
            }
            catch (OperationCanceledException) { if (IsLoaded) Reset("Download cancelled."); }
            catch (Exception ex)
            {
                CrashReporter.LogError("update download failed: " + ex.Message);
                Reset("Update failed: " + ex.Message);
            }
        }

        void Install()
        {
            var r = MessageBox.Show(this, "MicroCode will close and the installer will update it in place, then start MicroCode again.\n\nSave your work first. Continue?", "Install Update", MessageBoxButton.OKCancel, MessageBoxImage.Question);
            if (r != MessageBoxResult.OK) return;
            try { Close(); Updater.RunInstaller(_downloaded, _sha); }
            catch (Exception ex) { MessageBox.Show("Could not start the installer.\n\n" + ex.Message, "Install Update", MessageBoxButton.OK, MessageBoxImage.Warning); }
        }

        void Reset(string msg)
        {
            _progress.Visibility = Visibility.Collapsed;
            _status.Text = msg;
            _update.IsEnabled = true; _skip.IsEnabled = true;
            _later.Content = "Remind Me Later";
        }
    }
}
