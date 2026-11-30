// Windows Credential Manager store for secrets (port §5.2, the macOS Keychain counterpart): generic credentials owned by
// the signed-in Windows user, under the spec's account names (byok.<PROVIDER>_API_KEY, sub.<provider>,
// dotmini.enterprise.*). Values never go to settings.json, environment files, URLs, process arguments or logs.
// A value larger than one credential blob (2,560 bytes) is split over "<target>#2", "<target>#3", ….
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace MicroCode.Core
{
    public static class CredentialStore
    {
        const int CRED_TYPE_GENERIC = 1;
        const int CRED_PERSIST_LOCAL_MACHINE = 2;
        const int MaxBlob = 2560;
        const int MaxChunks = 16;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct CREDENTIAL
        {
            public int Flags;
            public int Type;
            public string TargetName;
            public string Comment;
            public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
            public int CredentialBlobSize;
            public IntPtr CredentialBlob;
            public int Persist;
            public int AttributeCount;
            public IntPtr Attributes;
            public string TargetAlias;
            public string UserName;
        }

        [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CredRead(string target, int type, int flags, out IntPtr credential);
        [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CredWrite(ref CREDENTIAL credential, int flags);
        [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CredDelete(string target, int type, int flags);
        [DllImport("advapi32.dll")]
        static extern void CredFree(IntPtr buffer);

        static string _prefix = "MicroCode/";
        /// <summary>Target-name prefix. Tests switch it so they never touch the user's real credentials.</summary>
        public static string Prefix { get { return _prefix; } set { _prefix = string.IsNullOrEmpty(value) ? "MicroCode/" : value; } }

        /// <summary>Win32 error of the last failed write (0 when it succeeded).</summary>
        public static int LastError;
        static readonly object Gate = new object();

        static string Target(string account, int chunk) { return Prefix + account + (chunk > 1 ? "#" + chunk : ""); }

        /// <summary>Reads one secret, or null when it is not stored.</summary>
        public static string Read(string account)
        {
            if (string.IsNullOrEmpty(account)) return null;
            lock (Gate)
            {
                string user;
                byte[] first = ReadBlob(Target(account, 1), out user);
                if (first == null) return null;
                int chunks = 1;
                if (user != null && user.StartsWith("chunks:")) int.TryParse(user.Substring(7), out chunks);
                var all = new List<byte>(first);
                for (int i = 2; i <= Math.Min(chunks, MaxChunks); i++)
                {
                    string ignored;
                    var part = ReadBlob(Target(account, i), out ignored);
                    if (part == null) return null; // torn write: treat as missing rather than return half a token
                    all.AddRange(part);
                }
                string v = Encoding.UTF8.GetString(all.ToArray());
                return v.Length == 0 ? null : v;
            }
        }

        /// <summary>Stores (or, for null/empty, deletes) one secret. False when Credential Manager refused it (LastError).</summary>
        public static bool Write(string account, string value)
        {
            if (string.IsNullOrEmpty(account)) return false;
            if (string.IsNullOrEmpty(value)) { Delete(account); return true; }
            byte[] bytes = Encoding.UTF8.GetBytes(value);
            int chunks = (bytes.Length + MaxBlob - 1) / MaxBlob;
            if (chunks > MaxChunks) { LastError = 87; return false; }
            lock (Gate)
            {
                for (int i = 1; i <= chunks; i++)
                {
                    int off = (i - 1) * MaxBlob, len = Math.Min(MaxBlob, bytes.Length - off);
                    var part = new byte[len];
                    Buffer.BlockCopy(bytes, off, part, 0, len);
                    if (!WriteBlob(Target(account, i), part, i == 1 ? "chunks:" + chunks : "chunk")) return false;
                }
                // drop stale tail chunks from a longer previous value
                for (int i = chunks + 1; i <= MaxChunks; i++) if (!CredDelete(Target(account, i), CRED_TYPE_GENERIC, 0)) break;
                LastError = 0;
                return true;
            }
        }

        public static void Delete(string account)
        {
            if (string.IsNullOrEmpty(account)) return;
            lock (Gate)
                for (int i = 1; i <= MaxChunks; i++)
                    if (!CredDelete(Target(account, i), CRED_TYPE_GENERIC, 0) && i > 1) break;
        }

        public static bool Has(string account) { return !string.IsNullOrEmpty(Read(account)); }

        static byte[] ReadBlob(string target, out string user)
        {
            user = null;
            IntPtr p;
            if (!CredRead(target, CRED_TYPE_GENERIC, 0, out p)) return null;
            try
            {
                var c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
                user = c.UserName;
                var data = new byte[c.CredentialBlobSize];
                if (c.CredentialBlobSize > 0) Marshal.Copy(c.CredentialBlob, data, 0, c.CredentialBlobSize);
                return data;
            }
            finally { CredFree(p); }
        }

        static bool WriteBlob(string target, byte[] data, string user)
        {
            IntPtr blob = Marshal.AllocHGlobal(Math.Max(1, data.Length));
            try
            {
                Marshal.Copy(data, 0, blob, data.Length);
                var c = new CREDENTIAL
                {
                    Type = CRED_TYPE_GENERIC,
                    TargetName = target,
                    Comment = "MicroCode",
                    CredentialBlobSize = data.Length,
                    CredentialBlob = blob,
                    Persist = CRED_PERSIST_LOCAL_MACHINE,
                    UserName = user
                };
                if (CredWrite(ref c, 0)) return true;
                LastError = Marshal.GetLastWin32Error();
                return false;
            }
            finally
            {
                // wipe the unmanaged copy of the secret before freeing it
                for (int i = 0; i < data.Length; i++) Marshal.WriteByte(blob, i, 0);
                Marshal.FreeHGlobal(blob);
            }
        }

        /// <summary>"sk-ab…wxyz" for UI rows; never the full value.</summary>
        public static string Mask(string secret)
        {
            if (string.IsNullOrEmpty(secret)) return "";
            if (secret.Length <= 10) return new string('•', 6);
            return secret.Substring(0, 5) + "…" + secret.Substring(secret.Length - 4);
        }
    }
}
