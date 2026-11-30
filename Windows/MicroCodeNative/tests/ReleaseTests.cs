// Release basics: version stamping, update-feed parsing + version compare + SHA-256 checksum lookup,
// crash reports with secret redaction, and UI Automation names for icon-only buttons. Offline, no UI shown.
using System;
using System.IO;
using System.Linq;
using System.Windows.Automation.Peers;
using MicroCode;
using MicroCode.Core;
using MicroCode.UI;
using MicroCode.Views;

static class ReleaseTests
{
    static int fail;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) fail++; }

    const string SampleRelease = @"{
  ""tag_name"": ""v2.5.47"", ""name"": ""MicroCode v2.5.47"", ""draft"": false, ""prerelease"": false,
  ""html_url"": ""https://github.com/Dotmini/microcode/releases/tag/v2.5.47"", ""published_at"": ""2026-12-01T10:00:00Z"",
  ""body"": ""## What's new\n- Windows installer"",
  ""assets"": [
    { ""name"": ""Dotmini_MicroCode_ARM64_Full.dmg"", ""size"": 100, ""browser_download_url"": ""https://github.com/Dotmini/microcode/releases/download/v2.5.47/Dotmini_MicroCode_ARM64_Full.dmg"" },
    { ""name"": ""Dotmini_MicroCode_Windows_x64_Setup.exe"", ""size"": 4242, ""browser_download_url"": ""https://github.com/Dotmini/microcode/releases/download/v2.5.47/Dotmini_MicroCode_Windows_x64_Setup.exe"" },
    { ""name"": ""SHA256SUMS-windows.txt"", ""size"": 200, ""browser_download_url"": ""https://github.com/Dotmini/microcode/releases/download/v2.5.47/SHA256SUMS-windows.txt"" },
    { ""name"": ""evil.exe"", ""size"": 1, ""browser_download_url"": ""http://example.com/evil.exe"" }
  ]
}";

    [STAThread]
    static int Main()
    {
        // ── version stamping ──
        Check(!string.IsNullOrEmpty(BuildInfo.Version) && AppInfo.Version == BuildInfo.Version, "AppInfo.Version comes from build.cmd (" + BuildInfo.Version + ")");
        Check(BuildInfo.Year.Length == 4 && AppInfo.Copyright.Contains(BuildInfo.Year), "copyright year is the build year (" + BuildInfo.Year + ")");
        var asm = typeof(BuildInfo).Assembly.GetName().Version;
        Check(asm.ToString() == BuildInfo.NumericVersion, "assembly version matches the stamped numeric version (" + asm + ")");

        // ── versions ──
        Check(Updater.CompareVersions("2.5.47", "2.5.46") > 0, "2.5.47 > 2.5.46");
        Check(Updater.CompareVersions("v2.10.0", "2.9.9") > 0, "numeric, not lexical (2.10.0 > 2.9.9)");
        Check(Updater.CompareVersions("2.5.47", "2.5.47-beta.1") > 0, "release beats its pre-release");
        Check(Updater.CompareVersions("2.5.47", "v2.5.47.0") == 0, "v prefix and trailing .0 ignored");
        Check(Updater.IsNewer("2.5.47", "2.5.46") && !Updater.IsNewer("2.5.46", "2.5.47") && !Updater.IsNewer("2.5.46", "2.5.46"), "IsNewer");
        Check(Updater.IsNewer("2.5.47", "dev-123") && Updater.IsNewer("2.5.47", "dev"), "development builds see every release as newer");
        Check(!Updater.IsNewer("garbage", "2.5.46"), "unparseable release tag is never offered");
        int[] parts; string pre;
        Check(!Updater.TryParseVersion("dev-12", out parts, out pre) && Updater.TryParseVersion("2.5.47-rc.2", out parts, out pre) && pre == "rc.2" && parts[2] == 47, "TryParseVersion");

        // ── release feed ──
        var r = Updater.ParseRelease(SampleRelease);
        Check(r.Tag == "v2.5.47" && r.Version == "2.5.47" && !r.Prerelease && r.Notes.Contains("Windows installer"), "ParseRelease: tag, version, notes");
        Check(r.InstallerUrl != null && r.InstallerUrl.EndsWith("/" + Updater.InstallerAssetName) && r.InstallerSize == 4242, "ParseRelease: installer asset");
        Check(r.ChecksumsUrl != null && r.ChecksumsUrl.EndsWith("/" + Updater.ChecksumAssetName), "ParseRelease: checksum asset");
        var r2 = Updater.ParseRelease(@"{""tag_name"":""v1.0.0"",""assets"":[{""name"":""Dotmini_MicroCode_Windows_x64_Setup.exe"",""browser_download_url"":""http://insecure.example/x.exe""}]}");
        Check(r2.InstallerUrl == null, "non-https asset URLs are ignored");
        var w = new UpdateWindow(r);
        Check(w.Title == "Software Update" && w.Content != null, "UpdateWindow builds (notes, Skip / Later / Update) without downloading");

        // ── checksums ──
        string h1 = new string('a', 64), h2 = new string('B', 64);
        string sums = "﻿" + h1 + "  Dotmini_MicroCode_Windows_x64.zip\r\n" + h2 + " *dist/Dotmini_MicroCode_Windows_x64_Setup.exe\n";
        Check(Updater.ParseChecksum(sums, Updater.PortableAssetName) == h1, "ParseChecksum: two-space format (BOM, CRLF)");
        Check(Updater.ParseChecksum(sums, Updater.InstallerAssetName) == h2.ToLowerInvariant(), "ParseChecksum: binary-mode '*' and a path prefix");
        Check(Updater.ParseChecksum(sums, "other.exe") == null && Updater.ParseChecksum("zz  x", "x") == null, "ParseChecksum: missing / malformed -> null");
        string tmp = Path.Combine(Path.GetTempPath(), "mc-release-tests-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        Directory.CreateDirectory(tmp);
        string f = Path.Combine(tmp, "abc.txt");
        File.WriteAllText(f, "abc");
        Check(Updater.Sha256File(f) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "Sha256File (FIPS 180-2 'abc' vector)");

        // ── redaction ──
        Check(CrashReporter.Redact("Authorization: Bearer abcdefghijklmnop12345") == "Authorization: Bearer [REDACTED]", "redacts bearer tokens");
        Check(!CrashReporter.Redact("GET https://generativelanguage.googleapis.com/v1/models?alt=sse&key=AIzaSyA12345678901234567890123456789012").Contains("AIza"), "redacts ?key= in URLs");
        Check(!CrashReporter.Redact("{\"apiKey\": \"sk-ant-api03-abcdefghijklmnopqrstu\"}").Contains("sk-ant"), "redacts JSON apiKey / Anthropic keys");
        Check(!CrashReporter.Redact("x-api-key: sk-proj-abcdefghijklmnopqrstuvwx").Contains("sk-proj"), "redacts x-api-key / OpenAI keys");
        Check(!CrashReporter.Redact("Authorization: Basic dXNlcjpwYXNzd29yZA==").Contains("dXNlcjpw"), "redacts Basic credentials");
        Check(!CrashReporter.Redact("clone https://bob:hunter22@git.example.com/r.git").Contains("hunter22"), "redacts URL passwords");
        Check(!CrashReporter.Redact("jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijk_xyz").Contains("eyJhbGci"), "redacts JWTs");
        Check(!CrashReporter.Redact("key mci-live-0123456789abcdef and ghp_abcdefghijklmnopqrstuvwxyz0123").Contains("0123456789abcdef"), "redacts Dotmini / GitHub tokens");
        Check(CrashReporter.Redact("token validation failed at line 12") == "token validation failed at line 12", "plain text untouched");

        // ── crash reports ──
        CrashReporter.UseDirectory(tmp);
        CrashReporter.Breadcrumb("opened settings with key=AIzaSyA12345678901234567890123456789012");
        string report = null;
        try { throw new InvalidOperationException("provider said: Authorization: Bearer sk-ant-api03-SECRETSECRETSECRET"); }
        catch (Exception ex) { report = CrashReporter.ReportException(ex, "test", true); }
        string latest = CrashReporter.LatestCrashText() ?? "";
        Check(report != null && File.Exists(report) && Path.GetFileName(report).StartsWith("Crash-test-"), "ReportException writes Crash-<kind>-<stamp>.log");
        Check(latest.Contains("InvalidOperationException") && latest.Contains("Recent breadcrumbs") && latest.Contains("MicroCode v" + BuildInfo.Version), "latest-crash.log has type, version and breadcrumbs");
        Check(!latest.Contains("SECRETSECRET") && !latest.Contains("AIzaSy"), "crash report and breadcrumbs are redacted");
        Check(CrashReporter.HasPendingCrash, "a fatal crash is flagged for the next launch");
        string crumbs = File.ReadAllText(CrashReporter.BreadcrumbsPath);
        Check(crumbs.Contains("opened settings") && !crumbs.Contains("AIzaSy"), "breadcrumbs.log on disk is redacted");
        CrashReporter.LogError("boom password=hunter2xyz");
        Check(File.ReadAllText(CrashReporter.ErrorsPath).Contains("boom") && !File.ReadAllText(CrashReporter.ErrorsPath).Contains("hunter2xyz"), "errors.log is redacted");

        // ── accessibility ──
        Check(A11y.LabelForSymbol("gearshape") == "Settings" && A11y.LabelForSymbol("sidebar.left") == "Toggle Sidebar" && A11y.LabelForSymbol("play.fill") == "Run", "SF Symbol labels");
        Check(A11y.LabelForSymbol("arrow.triangle.branch") == "Arrow triangle branch", "unknown symbols are humanized");
        var gear = V.Button(Sym.Icon("gearshape", 12, System.Windows.Media.Brushes.Gray), null);
        var gp = UIElementAutomationPeer.CreatePeerForElement(gear);
        Check(gp != null && gp.GetName() == "Settings" && gp.GetAutomationControlType() == AutomationControlType.Button, "icon-only Btn is a UIA Button named from its icon");
        var tipped = V.Button(Sym.Icon("iphone", 12, System.Windows.Media.Brushes.Gray), null);
        tipped.ToolTip = "Connect with Phone (Mobile Connect 2.0)";
        Check(UIElementAutomationPeer.CreatePeerForElement(tipped).GetName() == "Connect with Phone (Mobile Connect 2.0)", "tooltip wins over the icon label");
        var labelled = V.Button(V.H(4, Sym.Icon("play.fill", 9, System.Windows.Media.Brushes.Gray), V.T("Run", 11, System.Windows.FontWeights.Normal, System.Windows.Media.Brushes.Gray)), null);
        Check(UIElementAutomationPeer.CreatePeerForElement(labelled).GetName() == "Run", "visible label text is the name (icon glyph skipped)");
        int clicks = 0;
        var inv = V.Button(Sym.Icon("plus", 12, System.Windows.Media.Brushes.Gray), () => clicks++);
        var ip = UIElementAutomationPeer.CreatePeerForElement(inv);
        Check(ip.GetPattern(PatternInterface.Invoke) != null, "Btn supports the Invoke pattern");

        try { Directory.Delete(tmp, true); } catch (Exception) { }
        Console.WriteLine(fail == 0 ? "ALL PASS" : "FAILED " + fail);
        return fail == 0 ? 0 : 1;
    }
}
