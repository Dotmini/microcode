// Notebook "Your Cloud (SSH)" target: the Auto SSH server (synced with Remote Explorer profiles) and Auto ENV — cells run in a
// remote venv (~/.microcode/venv, created on first use) and a missing module is pip-installed once, then the cell re-runs
// (NotebookView.swift toolbar "Auto SSH" / "Auto ENV").
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using MicroCode.Core;

namespace MicroCode.Views
{
    public static class NbRemote
    {
        const string ProfileKey = "nbSshProfile";

        /// <summary>Remote Explorer servers (~/.ssh/config hosts and saved profiles).</summary>
        public static List<SSHConfigProfile> Servers()
        {
            var list = new List<SSHConfigProfile>();
            try { list.AddRange(SSHConfigParser.ParseDefaultConfig()); } catch (Exception ex) { System.Diagnostics.Debug.WriteLine("ssh config: " + ex.Message); }
            list.AddRange(RemoteProfileStore.LoadCustomProfiles());
            return list;
        }

        public static string SelectedName { get { return Defaults.Str(ProfileKey, ""); } set { Defaults.Set(ProfileKey, value ?? ""); } }

        /// <summary>The selected server, else the first Remote Explorer server, else the legacy "user@host" from Cloud GPU ▸ SSH.</summary>
        public static SSHConfigProfile Active()
        {
            var servers = Servers();
            string name = SelectedName;
            var p = servers.FirstOrDefault(s => s.Name == name) ?? (name.Length == 0 ? servers.FirstOrDefault() : null);
            if (p != null) return p;
            string legacy = Defaults.Str("cloudGpuSshTarget", "");
            if (legacy.Length == 0) return null;
            var prof = new SSHConfigProfile { Name = legacy, HostName = legacy };
            int at = legacy.IndexOf('@');
            if (at > 0) { prof.User = legacy.Substring(0, at); prof.HostName = legacy.Substring(at + 1); prof.Name = prof.HostName; }
            return prof;
        }

        /// <summary>Shell script run over ssh: ensure the venv, optionally pip-install a package, then run the cell on stdin.</summary>
        public static string BuildCommand(string code, string installPackage)
        {
            string marker = "__MC_EOF_" + Guid.NewGuid().ToString("N").Substring(0, 8) + "__";
            var sb = new System.Text.StringBuilder();
            sb.Append("VENV=\"$HOME/.microcode/venv\"; ");
            sb.Append("[ -x \"$VENV/bin/python\" ] || python3 -m venv \"$VENV\" >/dev/null 2>&1; ");
            sb.Append("PY=\"$VENV/bin/python\"; [ -x \"$PY\" ] || PY=python3; ");
            if (!string.IsNullOrEmpty(installPackage) && Regex.IsMatch(installPackage, "^[A-Za-z0-9._-]+$"))
                sb.Append("\"$PY\" -m pip install -q ").Append(installPackage).Append(" 1>&2; ");
            sb.Append("\"$PY\" - <<'").Append(marker).Append("'\n").Append(code ?? "").Append("\n").Append(marker);
            return sb.ToString();
        }

        static readonly Dictionary<string, string> PipNames = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            { "cv2", "opencv-python" }, { "sklearn", "scikit-learn" }, { "PIL", "pillow" }, { "yaml", "pyyaml" }, { "bs4", "beautifulsoup4" },
            { "skimage", "scikit-image" }, { "dotenv", "python-dotenv" }, { "Crypto", "pycryptodome" }
        };

        /// <summary>The pip package for "ModuleNotFoundError: No module named 'x.y'" in a cell's output, or null.</summary>
        public static string MissingPackage(string output)
        {
            var m = Regex.Match(output ?? "", @"ModuleNotFoundError: No module named '([A-Za-z0-9_.]+)'");
            if (!m.Success) return null;
            string top = m.Groups[1].Value.Split('.')[0];
            string pip;
            return PipNames.TryGetValue(top, out pip) ? pip : top.Replace('_', '-');
        }
    }
}
