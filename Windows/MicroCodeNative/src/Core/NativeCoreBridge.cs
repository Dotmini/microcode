// Native Rust acceleration bridge (microcode_core.dll) via lazy LoadLibraryW + GetProcAddress.
// Provides 10-40x faster multi-core workspace grep/glob/symbols, incremental cached RepoMap + BM25,
// fast Myers diff & 3-way merge, O(tail) incremental streaming sanitizer, single-pass secret redactor,
// and the in-process durable Rust agent_kernel state machine — with automatic pure-C# fallback if
// microcode_core.dll is absent.

using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Web.Script.Serialization;

namespace MicroCode.Core
{
    public static class NativeCoreBridge
    {
        public const uint ExpectedAbiVersion = 1;
        public const ulong CapSearch = 1UL << 0;
        public const ulong CapRepoMap = 1UL << 1;
        public const ulong CapDiff = 1UL << 2;
        public const ulong CapMerge3 = 1UL << 3;
        public const ulong CapSanitizer = 1UL << 4;
        public const ulong CapRedact = 1UL << 5;
        public const ulong CapKernel = 1UL << 6;

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr LoadLibraryW(string lpLibFileName);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Ansi)]
        static extern IntPtr GetProcAddress(IntPtr hModule, string lpProcName);

        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        delegate uint AbiVersionFn();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        delegate ulong CapabilitiesFn();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        delegate void FreeBufFn(IntPtr ptr, UIntPtr len);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        delegate int JsonCallFn(byte[] inBuf, UIntPtr inLen, out IntPtr outPtr, out UIntPtr outLen);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        delegate IntPtr SanitizerNewFn();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        delegate int SanitizerPushFn(IntPtr handle, byte[] inBuf, UIntPtr inLen, out IntPtr outPtr, out UIntPtr outLen);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        delegate int SanitizerFinishFn(IntPtr handle, out IntPtr outPtr, out UIntPtr outLen);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        delegate void SanitizerFreeFn(IntPtr handle);

        static readonly object _initLock = new object();
        static bool _initialized;
        static bool _available;
        static ulong _caps;
        static string _loadedPath;

        static FreeBufFn _freeBuf;
        static JsonCallFn _grepWorkspace;
        static JsonCallFn _globFiles;
        static JsonCallFn _findSymbols;
        static JsonCallFn _repoMap;
        static JsonCallFn _codebaseSearch;
        static JsonCallFn _diffLines;
        static JsonCallFn _merge3;
        static JsonCallFn _redactSecrets;
        static JsonCallFn _kernelDispatch;
        static SanitizerNewFn _sanNew;
        static SanitizerPushFn _sanPush;
        static SanitizerFinishFn _sanFinish;
        static SanitizerFreeFn _sanFree;

        [ThreadStatic] static JavaScriptSerializer _js;
        static JavaScriptSerializer Js { get { return _js ?? (_js = new JavaScriptSerializer { MaxJsonLength = int.MaxValue }); } }

        public static bool IsAvailable { get { EnsureLoaded(); return _available; } }
        public static ulong Capabilities { get { EnsureLoaded(); return _caps; } }
        public static string LoadedPath { get { EnsureLoaded(); return _loadedPath; } }

        public static void EnsureLoaded()
        {
            if (_initialized) return;
            lock (_initLock)
            {
                if (_initialized) return;
                _initialized = true;
                if (IntPtr.Size != 8) return; // x64 native DLL only
                try
                {
                    string exeDir = AppDomain.CurrentDomain.BaseDirectory ?? Environment.CurrentDirectory;
                    string[] candidates =
                    {
                        Path.Combine(exeDir, "microcode_core.dll"),
                        Path.Combine(exeDir, "native", "microcode_core.dll"),
                        Path.GetFullPath(Path.Combine(exeDir, "..", "..", "microcode_core", "target", "release", "microcode_core.dll")),
                        Path.GetFullPath(Path.Combine(exeDir, "..", "..", "..", "microcode_core", "target", "release", "microcode_core.dll"))
                    };
                    IntPtr h = IntPtr.Zero;
                    string found = null;
                    for (int i = 0; i < candidates.Length; i++)
                    {
                        if (File.Exists(candidates[i]))
                        {
                            h = LoadLibraryW(candidates[i]);
                            if (h != IntPtr.Zero) { found = candidates[i]; break; }
                        }
                    }
                    if (h == IntPtr.Zero) return;

                    var abiFn = Bind<AbiVersionFn>(h, "mc_abi_version");
                    var capsFn = Bind<CapabilitiesFn>(h, "mc_capabilities");
                    _freeBuf = Bind<FreeBufFn>(h, "mc_free_buf");
                    if (abiFn == null || capsFn == null || _freeBuf == null) return;
                    if (abiFn() != ExpectedAbiVersion) return;

                    _caps = capsFn();
                    _grepWorkspace = Bind<JsonCallFn>(h, "mc_grep_workspace");
                    _globFiles = Bind<JsonCallFn>(h, "mc_glob_files");
                    _findSymbols = Bind<JsonCallFn>(h, "mc_find_symbols");
                    _repoMap = Bind<JsonCallFn>(h, "mc_repo_map");
                    _codebaseSearch = Bind<JsonCallFn>(h, "mc_codebase_search");
                    _diffLines = Bind<JsonCallFn>(h, "mc_diff_lines");
                    _merge3 = Bind<JsonCallFn>(h, "mc_merge3");
                    _redactSecrets = Bind<JsonCallFn>(h, "mc_redact_secrets");
                    _kernelDispatch = Bind<JsonCallFn>(h, "mc_kernel_dispatch");
                    _sanNew = Bind<SanitizerNewFn>(h, "mc_sanitizer_new");
                    _sanPush = Bind<SanitizerPushFn>(h, "mc_sanitizer_push");
                    _sanFinish = Bind<SanitizerFinishFn>(h, "mc_sanitizer_finish");
                    _sanFree = Bind<SanitizerFreeFn>(h, "mc_sanitizer_free");

                    _loadedPath = found;
                    _available = true;
                }
                catch { _available = false; }
            }
        }

        static T Bind<T>(IntPtr module, string name) where T : class
        {
            IntPtr p = GetProcAddress(module, name);
            if (p == IntPtr.Zero) return null;
            return Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T;
        }

        static string ConsumeNativeString(IntPtr ptr, UIntPtr len)
        {
            if (ptr == IntPtr.Zero) return "";
            int n = checked((int)len.ToUInt64());
            try
            {
                if (n <= 0) return "";
                var bytes = new byte[n];
                Marshal.Copy(ptr, bytes, 0, n);
                return Encoding.UTF8.GetString(bytes);
            }
            finally
            {
                if (_freeBuf != null) _freeBuf(ptr, len);
            }
        }

        static bool CallJson(JsonCallFn fn, string reqJson, out string respJson)
        {
            respJson = null;
            EnsureLoaded();
            if (!_available || fn == null) return false;
            try
            {
                byte[] input = Encoding.UTF8.GetBytes(reqJson ?? "");
                IntPtr outPtr;
                UIntPtr outLen;
                int rc = fn(input, new UIntPtr((ulong)input.Length), out outPtr, out outLen);
                respJson = ConsumeNativeString(outPtr, outLen);
                return rc == 0;
            }
            catch { return false; }
        }

        public static bool TryGrepWorkspace(string root, string pattern, string include, bool caseSensitive, bool isRegex, int maxResults, out List<Dictionary<string, object>> hits)
        {
            hits = null;
            EnsureLoaded();
            if (!_available || _grepWorkspace == null) return false;
            string json;
            var req = new Dictionary<string, object>
            {
                { "root", root ?? "" },
                { "pattern", pattern ?? "" },
                { "include", include },
                { "case_sensitive", caseSensitive },
                { "is_regex", isRegex },
                { "max_results", maxResults }
            };
            if (!CallJson(_grepWorkspace, Js.Serialize(req), out json)) return false;
            try
            {
                var arr = Js.DeserializeObject(json) as object[];
                if (arr == null) return false;
                hits = new List<Dictionary<string, object>>(arr.Length);
                foreach (var item in arr)
                {
                    var d = item as Dictionary<string, object>;
                    if (d != null) hits.Add(d);
                }
                return true;
            }
            catch { return false; }
        }

        public static bool TryGlobFiles(string root, string pattern, int maxResults, out List<string> files)
        {
            files = null;
            EnsureLoaded();
            if (!_available || _globFiles == null) return false;
            string json;
            var req = new Dictionary<string, object>
            {
                { "root", root ?? "" },
                { "pattern", pattern ?? "" },
                { "max_results", maxResults }
            };
            if (!CallJson(_globFiles, Js.Serialize(req), out json)) return false;
            try
            {
                var arr = Js.DeserializeObject(json) as object[];
                if (arr == null) return false;
                files = new List<string>(arr.Length);
                foreach (var item in arr) if (item is string) files.Add((string)item);
                return true;
            }
            catch { return false; }
        }

        public static bool TryFindSymbols(string root, string query, int maxResults, out List<Dictionary<string, object>> symbols)
        {
            symbols = null;
            EnsureLoaded();
            if (!_available || _findSymbols == null) return false;
            string json;
            var req = new Dictionary<string, object>
            {
                { "root", root ?? "" },
                { "query", query ?? "" },
                { "max_results", maxResults }
            };
            if (!CallJson(_findSymbols, Js.Serialize(req), out json)) return false;
            try
            {
                var arr = Js.DeserializeObject(json) as object[];
                if (arr == null) return false;
                symbols = new List<Dictionary<string, object>>(arr.Length);
                foreach (var item in arr)
                {
                    var d = item as Dictionary<string, object>;
                    if (d != null) symbols.Add(d);
                }
                return true;
            }
            catch { return false; }
        }

        public static bool TryBuildRepoMap(string root, int maxFiles, int charBudget, out string repoMap)
        {
            repoMap = null;
            EnsureLoaded();
            if (!_available || _repoMap == null) return false;
            string json;
            var req = new Dictionary<string, object>
            {
                { "root", root ?? "" },
                { "max_files", maxFiles },
                { "char_budget", charBudget }
            };
            if (!CallJson(_repoMap, Js.Serialize(req), out json)) return false;
            try
            {
                var obj = Js.DeserializeObject(json) as Dictionary<string, object>;
                object v;
                if (obj != null && obj.TryGetValue("repo_map", out v) && v is string) { repoMap = (string)v; return true; }
                return false;
            }
            catch { return false; }
        }

        public static bool TryCodebaseSearch(string root, string query, int limit, out List<Dictionary<string, object>> hits)
        {
            hits = null;
            EnsureLoaded();
            if (!_available || _codebaseSearch == null) return false;
            string json;
            var req = new Dictionary<string, object>
            {
                { "root", root ?? "" },
                { "query", query ?? "" },
                { "limit", limit }
            };
            if (!CallJson(_codebaseSearch, Js.Serialize(req), out json)) return false;
            try
            {
                var arr = Js.DeserializeObject(json) as object[];
                if (arr == null) return false;
                hits = new List<Dictionary<string, object>>(arr.Length);
                foreach (var item in arr)
                {
                    var d = item as Dictionary<string, object>;
                    if (d != null) hits.Add(d);
                }
                return true;
            }
            catch { return false; }
        }

        public static bool TryDiffLines(string oldText, string newText, out Dictionary<string, object> diffResult)
        {
            diffResult = null;
            EnsureLoaded();
            if (!_available || _diffLines == null) return false;
            string json;
            var req = new Dictionary<string, object>
            {
                { "old_text", oldText ?? "" },
                { "new_text", newText ?? "" }
            };
            if (!CallJson(_diffLines, Js.Serialize(req), out json)) return false;
            try { diffResult = Js.DeserializeObject(json) as Dictionary<string, object>; return diffResult != null; }
            catch { return false; }
        }

        public static bool TryMerge3(string baseText, string oursText, string theirsText, bool preferTheirs, out string merged, out bool hasConflicts)
        {
            merged = null; hasConflicts = false;
            EnsureLoaded();
            if (!_available || _merge3 == null) return false;
            string json;
            var req = new Dictionary<string, object>
            {
                { "base", baseText ?? "" },
                { "ours", oursText ?? "" },
                { "theirs", theirsText ?? "" },
                { "prefer_theirs", preferTheirs }
            };
            if (!CallJson(_merge3, Js.Serialize(req), out json)) return false;
            try
            {
                var d = Js.DeserializeObject(json) as Dictionary<string, object>;
                if (d == null) return false;
                object mv, cv;
                if (d.TryGetValue("merged", out mv) && mv is string) merged = (string)mv;
                if (d.TryGetValue("has_conflicts", out cv) && cv is bool) hasConflicts = (bool)cv;
                return merged != null;
            }
            catch { return false; }
        }

        public static bool TryRedactSecrets(string input, out string redacted)
        {
            redacted = null;
            if (string.IsNullOrEmpty(input)) { redacted = input ?? ""; return true; }
            EnsureLoaded();
            if (!_available || _redactSecrets == null) return false;
            return CallJson(_redactSecrets, input, out redacted);
        }

        public static bool TryKernelDispatch(Dictionary<string, object> command, out Dictionary<string, object> result)
        {
            result = null;
            EnsureLoaded();
            if (!_available || _kernelDispatch == null) return false;
            string json;
            if (!CallJson(_kernelDispatch, Js.Serialize(command), out json)) return false;
            try { result = Js.DeserializeObject(json) as Dictionary<string, object>; return result != null; }
            catch { return false; }
        }

        /// <summary>
        /// O(tail) incremental streaming artifact sanitizer. Uses Rust microcode_core.dll when loaded,
        /// and falls back to an identical O(tail) managed state machine when absent.
        /// </summary>
        public sealed class IncrementalStreamSanitizer : IDisposable
        {
            IntPtr _nativeHandle;
            readonly StringBuilder _pending = new StringBuilder(256);
            string _activeClose;
            bool _disposed;

            static readonly string[][] BlockTags =
            {
                new[] { "<thought>", "</thought>" },
                new[] { "<think>", "</think>" },
                new[] { "<tool_call>", "</tool_call>" },
                new[] { "<function_calls>", "</function_calls>" },
                new[] { "<|thought|>", "<|/thought|>" },
                new[] { "<|tool_call|>", "<|/tool_call|>" }
            };
            static readonly string[] InlineMarkers = { "<|python_tag|>", "[TOOL_CALLS]", "<|im_end|>" };

            public IncrementalStreamSanitizer()
            {
                EnsureLoaded();
                if (_available && _sanNew != null && _sanPush != null && _sanFinish != null && _sanFree != null)
                {
                    try { _nativeHandle = _sanNew(); } catch { _nativeHandle = IntPtr.Zero; }
                }
            }

            public string Push(string chunk)
            {
                if (string.IsNullOrEmpty(chunk)) return "";
                if (_nativeHandle != IntPtr.Zero)
                {
                    try
                    {
                        byte[] bytes = Encoding.UTF8.GetBytes(chunk);
                        IntPtr outPtr;
                        UIntPtr outLen;
                        if (_sanPush(_nativeHandle, bytes, new UIntPtr((ulong)bytes.Length), out outPtr, out outLen) == 0)
                            return ConsumeNativeString(outPtr, outLen);
                    }
                    catch { }
                }
                _pending.Append(chunk);
                return DrainManaged(false);
            }

            public string Finish()
            {
                if (_nativeHandle != IntPtr.Zero)
                {
                    try
                    {
                        IntPtr outPtr;
                        UIntPtr outLen;
                        if (_sanFinish(_nativeHandle, out outPtr, out outLen) == 0)
                            return ConsumeNativeString(outPtr, outLen);
                    }
                    catch { }
                }
                return DrainManaged(true);
            }

            string DrainManaged(bool eof)
            {
                var outSb = new StringBuilder();
                while (true)
                {
                    string cur = _pending.ToString();
                    if (_activeClose != null)
                    {
                        int closeIdx = cur.IndexOf(_activeClose, StringComparison.OrdinalIgnoreCase);
                        if (closeIdx >= 0)
                        {
                            _pending.Remove(0, closeIdx + _activeClose.Length);
                            _activeClose = null;
                            continue;
                        }
                        if (eof)
                        {
                            _pending.Clear();
                            _activeClose = null;
                        }
                        else
                        {
                            int keep = _activeClose.Length - 1;
                            if (_pending.Length > keep) _pending.Remove(0, _pending.Length - keep);
                        }
                        break;
                    }

                    int bestPos = -1, bestLen = 0;
                    string bestClose = null;
                    for (int i = 0; i < BlockTags.Length; i++)
                    {
                        int p = cur.IndexOf(BlockTags[i][0], StringComparison.OrdinalIgnoreCase);
                        if (p >= 0 && (bestPos < 0 || p < bestPos)) { bestPos = p; bestLen = BlockTags[i][0].Length; bestClose = BlockTags[i][1]; }
                    }
                    for (int i = 0; i < InlineMarkers.Length; i++)
                    {
                        int p = cur.IndexOf(InlineMarkers[i], StringComparison.Ordinal);
                        if (p >= 0 && (bestPos < 0 || p < bestPos)) { bestPos = p; bestLen = InlineMarkers[i].Length; bestClose = null; }
                    }
                    if (bestPos >= 0)
                    {
                        if (bestPos > 0) outSb.Append(cur, 0, bestPos);
                        _pending.Remove(0, bestPos + bestLen);
                        _activeClose = bestClose;
                        continue;
                    }
                    if (eof)
                    {
                        outSb.Append(cur);
                        _pending.Clear();
                        break;
                    }
                    int hold = 0;
                    int scanStart = Math.Max(0, cur.Length - 20);
                    int lt = cur.LastIndexOf('<', cur.Length - 1, cur.Length - scanStart);
                    if (lt >= 0) hold = cur.Length - lt;
                    else
                    {
                        int lb = cur.LastIndexOf('[', cur.Length - 1, cur.Length - scanStart);
                        if (lb >= 0) hold = cur.Length - lb;
                    }
                    int safe = cur.Length - hold;
                    if (safe > 0)
                    {
                        outSb.Append(cur, 0, safe);
                        _pending.Remove(0, safe);
                    }
                    break;
                }
                return outSb.ToString();
            }

            public void Dispose()
            {
                if (_disposed) return;
                _disposed = true;
                if (_nativeHandle != IntPtr.Zero && _sanFree != null)
                {
                    try { _sanFree(_nativeHandle); } catch { }
                    _nativeHandle = IntPtr.Zero;
                }
            }
        }
    }
}
