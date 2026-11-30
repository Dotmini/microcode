// Who may use MicroCode's local HTTP servers (phone companion, MCP / auth bridge, collaboration host) without presenting a
// token — the C# twin of MicroCode/Services/LocalServerTrust.swift.
//
// "Came from 127.0.0.1" is not enough: (1) the online relay and tunnels forward remote requests to 127.0.0.1, (2) any web
// page open in the user's browser can send requests to 127.0.0.1, and (3) DNS rebinding makes such a page same-origin. A
// request counts as "this PC" only when it arrives on loopback, carries no proxy / relay header, addresses a loopback Host,
// and — if a browser sent it — comes from a loopback Origin. Everything else must authenticate.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace MicroCode.Core
{
    public static class LocalServerTrust
    {
        /// <summary>Headers added by the Dotmini relay, reverse proxies and tunnels (cloudflared, localhost.run, nginx…).</summary>
        public static readonly string[] ForwardingHeaders =
        {
            "x-dotmini-relay", "x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "forwarded",
            "x-real-ip", "cf-connecting-ip", "cf-ray", "true-client-ip", "via"
        };

        /// <summary>headers: any key casing.</summary>
        public static bool IsTrustedLocalRequest(string remoteIp, IDictionary<string, string> headers)
        {
            if (!IsLoopbackAddress(remoteIp)) return false;
            var h = Lower(headers);
            if (ForwardingHeaders.Any(k => h.ContainsKey(k))) return false;
            string host; h.TryGetValue("host", out host);
            if (!IsLoopbackHost(host)) return false;
            string origin;
            if (h.TryGetValue("origin", out origin) && !string.IsNullOrEmpty(origin))
                return origin != "null" && IsLoopbackOrigin(origin); // sandboxed iframes / file:// pages send "null"
            return true;
        }

        public static bool HasForwardingHeader(IDictionary<string, string> headers)
        {
            var h = Lower(headers);
            return ForwardingHeaders.Any(k => h.ContainsKey(k));
        }

        static Dictionary<string, string> Lower(IDictionary<string, string> headers)
        {
            var d = new Dictionary<string, string>(StringComparer.Ordinal);
            if (headers != null) foreach (var kv in headers) if (kv.Key != null) d[kv.Key.Trim().ToLowerInvariant()] = kv.Value;
            return d;
        }

        public static bool IsLoopbackAddress(string ip)
        {
            string t = (ip ?? "").Trim().Trim('[', ']');
            return t == "127.0.0.1" || t == "::1" || t == "::ffff:127.0.0.1";
        }

        /// <summary>localhost, 127.0.0.1, [::1], with or without a port. A missing Host (HTTP/1.0 tools) counts as loopback.</summary>
        public static bool IsLoopbackHost(string host)
        {
            string raw = (host ?? "").Trim().ToLowerInvariant();
            if (raw.Length == 0) return true;
            string name;
            if (raw.StartsWith("[")) { int end = raw.IndexOf(']'); name = end > 0 ? raw.Substring(1, end - 1) : raw.Substring(1); }
            else { int colon = raw.IndexOf(':'); name = colon >= 0 ? raw.Substring(0, colon) : raw; }
            return name == "localhost" || name == "127.0.0.1" || name == "::1";
        }

        public static bool IsLoopbackOrigin(string origin)
        {
            Uri u;
            if (!Uri.TryCreate(origin ?? "", UriKind.Absolute, out u)) return false;
            if (u.Scheme != "http" && u.Scheme != "https") return false;
            string host = u.Host.ToLowerInvariant().Trim('[', ']');
            return host == "localhost" || host == "127.0.0.1" || host == "::1";
        }

        /// <summary>True when the Host header names this machine as the client reached it: loopback, or one of the given LAN /
        /// tunnel host names (an attacker's rebinding domain is none of them).</summary>
        public static bool IsAllowedHost(string host, IEnumerable<string> extraHostNames)
        {
            if (IsLoopbackHost(host)) return true;
            string raw = (host ?? "").Trim().ToLowerInvariant();
            string name;
            if (raw.StartsWith("[")) { int end = raw.IndexOf(']'); name = end > 0 ? raw.Substring(1, end - 1) : raw.Substring(1); }
            else { int colon = raw.IndexOf(':'); name = colon >= 0 ? raw.Substring(0, colon) : raw; }
            if (extraHostNames == null) return false;
            foreach (var e in extraHostNames)
            {
                string x = (e ?? "").Trim().ToLowerInvariant().Trim('[', ']');
                if (x.Length > 0 && x == name) return true;
            }
            return false;
        }

        /// <summary>The Origin of a browser request is acceptable when it is the server's own origin (same host the request was
        /// sent to) or loopback. No Origin (native clients, top-level navigations in older browsers) is acceptable too.</summary>
        public static bool IsSameOrLoopbackOrigin(string origin, string host)
        {
            if (string.IsNullOrEmpty(origin)) return true;
            if (origin == "null") return false;
            if (IsLoopbackOrigin(origin)) return true;
            Uri u;
            if (!Uri.TryCreate(origin, UriKind.Absolute, out u) || (u.Scheme != "http" && u.Scheme != "https")) return false;
            string h = (host ?? "").Trim().ToLowerInvariant();
            if (h.Length == 0) return false;
            string originAuthority = u.IsDefaultPort ? u.Host.ToLowerInvariant() : (u.Host.ToLowerInvariant() + ":" + u.Port);
            if (originAuthority == h) return true;
            // Host without a port vs. an origin on the scheme's default port
            return u.IsDefaultPort && u.Host.ToLowerInvariant() == h;
        }

        public static bool ConstantTimeEquals(string a, string b)
        {
            if (string.IsNullOrEmpty(a) || b == null) return false;
            var x = Encoding.UTF8.GetBytes(a); var y = Encoding.UTF8.GetBytes(b);
            if (x.Length != y.Length) return false;
            int diff = 0;
            for (int i = 0; i < x.Length; i++) diff |= x[i] ^ y[i];
            return diff == 0;
        }

        /// <summary>32 random bytes as lowercase hex.</summary>
        public static string NewToken()
        {
            var b = new byte[32];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(b);
            return BitConverter.ToString(b).Replace("-", "").ToLowerInvariant();
        }

        /// <summary>base64url without padding (RFC 7636 §A).</summary>
        public static string Base64Url(byte[] b)
        {
            return Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        }

        /// <summary>PKCE S256: BASE64URL(SHA256(ASCII(verifier))).</summary>
        public static string PkceChallenge(string verifier)
        {
            using (var sha = SHA256.Create()) return Base64Url(sha.ComputeHash(Encoding.ASCII.GetBytes(verifier ?? "")));
        }

        /// <summary>A PKCE code verifier: 32 random bytes, base64url (43 chars, within RFC 7636's 43–128).</summary>
        public static string NewPkceVerifier()
        {
            var b = new byte[32];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(b);
            return Base64Url(b);
        }
    }
}
