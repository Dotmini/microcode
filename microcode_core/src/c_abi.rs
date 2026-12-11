//! Panic-safe, zero-leak C-ABI surface for Windows Native C# P/Invoke (`microcode_core.dll`).
//!
//! All exports live alongside (and never modify) the macOS UniFFI 0.28 exports.
//! Convention:
//!   - Input:  UTF-8 JSON byte slice `(ptr: *const u8, len: usize)`
//!   - Output: heap-allocated UTF-8 JSON buffer returned via `(out_ptr, out_len)`
//!   - Caller frees output buffer with `mc_free_buf(out_ptr, out_len)`
//!   - Return: `0` on success, non-zero error code on failure (error JSON still written to out_ptr)

use crate::fast_diff;
use crate::fast_kernel::{self, KernelCommand};
use crate::fast_sanitizer::{self, StreamSanitizer};
use crate::fast_search;
use serde::Deserialize;
use serde_json::json;
use std::path::Path;
use std::slice;

pub const MC_ABI_VERSION: u32 = 1;

pub const CAP_SEARCH: u64 = 1 << 0;
pub const CAP_REPOMAP: u64 = 1 << 1;
pub const CAP_DIFF: u64 = 1 << 2;
pub const CAP_MERGE3: u64 = 1 << 3;
pub const CAP_SANITIZER: u64 = 1 << 4;
pub const CAP_REDACT: u64 = 1 << 5;
pub const CAP_KERNEL: u64 = 1 << 6;

#[no_mangle]
pub extern "C" fn mc_abi_version() -> u32 {
    MC_ABI_VERSION
}

#[no_mangle]
pub extern "C" fn mc_capabilities() -> u64 {
    CAP_SEARCH | CAP_REPOMAP | CAP_DIFF | CAP_MERGE3 | CAP_SANITIZER | CAP_REDACT | CAP_KERNEL
}

#[no_mangle]
pub unsafe extern "C" fn mc_free_buf(ptr: *mut u8, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    let _ = Vec::from_raw_parts(ptr, len, len);
}

unsafe fn read_utf8<'a>(ptr: *const u8, len: usize) -> Result<&'a str, String> {
    if len == 0 {
        return Ok("");
    }
    if ptr.is_null() {
        return Err("Null input pointer".into());
    }
    let bytes = slice::from_raw_parts(ptr, len);
    std::str::from_utf8(bytes).map_err(|e| format!("Invalid UTF-8: {}", e))
}

unsafe fn write_out(data: String, out_ptr: *mut *mut u8, out_len: *mut usize) {
    if out_ptr.is_null() || out_len.is_null() {
        return;
    }
    let mut boxed = data.into_bytes().into_boxed_slice();
    let len = boxed.len();
    let ptr = boxed.as_mut_ptr();
    std::mem::forget(boxed);
    *out_ptr = ptr;
    *out_len = len;
}

unsafe fn run_json_ffi<F>(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
    f: F,
) -> i32
where
    F: FnOnce(&str) -> Result<String, String> + std::panic::UnwindSafe,
{
    let res = std::panic::catch_unwind(|| {
        let input = read_utf8(in_ptr, in_len)?;
        f(input)
    });
    match res {
        Ok(Ok(json_str)) => {
            write_out(json_str, out_ptr, out_len);
            0
        }
        Ok(Err(err)) => {
            write_out(json!({ "error": err }).to_string(), out_ptr, out_len);
            1
        }
        Err(_) => {
            write_out(json!({ "error": "Rust FFI panic caught" }).to_string(), out_ptr, out_len);
            2
        }
    }
}

#[derive(Deserialize)]
struct GrepReq {
    root: String,
    pattern: String,
    #[serde(default)]
    include: Option<String>,
    #[serde(default)]
    case_sensitive: bool,
    #[serde(default = "default_true")]
    is_regex: bool,
    #[serde(default = "default_grep_max")]
    max_results: usize,
}
fn default_true() -> bool { true }
fn default_grep_max() -> usize { 200 }

#[no_mangle]
pub unsafe extern "C" fn mc_grep_workspace(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        let req: GrepReq = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        let hits = fast_search::grep_workspace(
            Path::new(&req.root),
            &req.pattern,
            req.include.as_deref(),
            req.case_sensitive,
            req.is_regex,
            req.max_results,
        )?;
        serde_json::to_string(&hits).map_err(|e| e.to_string())
    })
}

#[derive(Deserialize)]
struct GlobReq {
    root: String,
    #[serde(default)]
    pattern: String,
    #[serde(default = "default_glob_max")]
    max_results: usize,
}
fn default_glob_max() -> usize { 1000 }

#[no_mangle]
pub unsafe extern "C" fn mc_glob_files(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        let req: GlobReq = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        let files = fast_search::glob_files(Path::new(&req.root), &req.pattern, req.max_results);
        serde_json::to_string(&files).map_err(|e| e.to_string())
    })
}

#[derive(Deserialize)]
struct SymbolReq {
    root: String,
    #[serde(default)]
    query: String,
    #[serde(default = "default_sym_max")]
    max_results: usize,
}
fn default_sym_max() -> usize { 100 }

#[no_mangle]
pub unsafe extern "C" fn mc_find_symbols(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        let req: SymbolReq = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        let hits = fast_search::find_symbols(Path::new(&req.root), &req.query, req.max_results)?;
        serde_json::to_string(&hits).map_err(|e| e.to_string())
    })
}

#[derive(Deserialize)]
struct RepoMapReq {
    root: String,
    #[serde(default = "default_map_files")]
    max_files: usize,
    #[serde(default = "default_map_budget")]
    char_budget: usize,
}
fn default_map_files() -> usize { 120 }
fn default_map_budget() -> usize { 24_000 }

#[no_mangle]
pub unsafe extern "C" fn mc_repo_map(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        let req: RepoMapReq = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        let map = fast_search::build_repo_map(Path::new(&req.root), req.max_files, req.char_budget)?;
        serde_json::to_string(&json!({ "repo_map": map })).map_err(|e| e.to_string())
    })
}

#[derive(Deserialize)]
struct CodebaseSearchReq {
    root: String,
    query: String,
    #[serde(default = "default_search_limit")]
    limit: usize,
}
fn default_search_limit() -> usize { 20 }

#[no_mangle]
pub unsafe extern "C" fn mc_codebase_search(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        let req: CodebaseSearchReq = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        let hits = fast_search::codebase_search(Path::new(&req.root), &req.query, req.limit)?;
        serde_json::to_string(&hits).map_err(|e| e.to_string())
    })
}

#[derive(Deserialize)]
struct DiffReq {
    old_text: String,
    new_text: String,
    #[serde(default = "default_diff_max")]
    max_edit_dist: usize,
}
fn default_diff_max() -> usize { 4096 }

#[no_mangle]
pub unsafe extern "C" fn mc_diff_lines(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        let req: DiffReq = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        let out = fast_diff::diff_lines(&req.old_text, &req.new_text, req.max_edit_dist);
        serde_json::to_string(&out).map_err(|e| e.to_string())
    })
}

#[derive(Deserialize)]
struct Merge3Req {
    base: String,
    ours: String,
    theirs: String,
    #[serde(default)]
    prefer_theirs: bool,
}

#[no_mangle]
pub unsafe extern "C" fn mc_merge3(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        let req: Merge3Req = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        let out = fast_diff::merge3(&req.base, &req.ours, &req.theirs, req.prefer_theirs);
        serde_json::to_string(&out).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub unsafe extern "C" fn mc_redact_secrets(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        Ok(fast_sanitizer::redact_secrets(raw))
    })
}

#[no_mangle]
pub extern "C" fn mc_sanitizer_new() -> *mut StreamSanitizer {
    Box::into_raw(Box::new(StreamSanitizer::new()))
}

#[no_mangle]
pub unsafe extern "C" fn mc_sanitizer_push(
    handle: *mut StreamSanitizer,
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    if handle.is_null() {
        return 1;
    }
    let sanitizer = &mut *handle;
    let res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let chunk = read_utf8(in_ptr, in_len)?;
        Ok::<String, String>(sanitizer.push(chunk))
    }));
    match res {
        Ok(Ok(delta)) => {
            write_out(delta, out_ptr, out_len);
            0
        }
        _ => 1,
    }
}

#[no_mangle]
pub unsafe extern "C" fn mc_sanitizer_finish(
    handle: *mut StreamSanitizer,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    if handle.is_null() {
        return 1;
    }
    let sanitizer = &mut *handle;
    let tail = sanitizer.finish();
    write_out(tail, out_ptr, out_len);
    0
}

#[no_mangle]
pub unsafe extern "C" fn mc_sanitizer_free(handle: *mut StreamSanitizer) {
    if !handle.is_null() {
        let _ = Box::from_raw(handle);
    }
}

#[no_mangle]
pub unsafe extern "C" fn mc_kernel_dispatch(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    run_json_ffi(in_ptr, in_len, out_ptr, out_len, |raw| {
        let cmd: KernelCommand = serde_json::from_str(raw).map_err(|e| e.to_string())?;
        let val = fast_kernel::dispatch(cmd)?;
        serde_json::to_string(&val).map_err(|e| e.to_string())
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::ptr;

    unsafe fn call_json(
        f: unsafe extern "C" fn(*const u8, usize, *mut *mut u8, *mut usize) -> i32,
        input: &str,
    ) -> (i32, String) {
        let mut out_ptr: *mut u8 = ptr::null_mut();
        let mut out_len: usize = 0;
        let rc = f(input.as_ptr(), input.len(), &mut out_ptr, &mut out_len);
        let text = if !out_ptr.is_null() && out_len > 0 {
            let s = std::str::from_utf8(slice::from_raw_parts(out_ptr, out_len))
                .unwrap()
                .to_string();
            mc_free_buf(out_ptr, out_len);
            s
        } else {
            String::new()
        };
        (rc, text)
    }

    #[test]
    fn test_abi_and_caps() {
        assert_eq!(mc_abi_version(), 1);
        let caps = mc_capabilities();
        assert_ne!(caps & CAP_SEARCH, 0);
        assert_ne!(caps & CAP_KERNEL, 0);
    }

    #[test]
    fn test_search_repomap_and_codebase_search() {
        let dir = std::env::temp_dir().join(format!("mc_core_test_{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(dir.join("src")).unwrap();
        fs::write(
            dir.join("src/auth.rs"),
            "pub struct AuthEngine {}\npub fn verify_jwt_token(token: &str) -> bool { !token.is_empty() }\n",
        )
        .unwrap();
        fs::write(
            dir.join("src/main.rs"),
            "fn main() { let _ = verify_jwt_token(\"abc\"); }\n",
        )
        .unwrap();

        unsafe {
            let (rc, grep_json) = call_json(
                mc_grep_workspace,
                &json!({ "root": dir, "pattern": "verify_jwt_token" }).to_string(),
            );
            assert_eq!(rc, 0);
            assert!(grep_json.contains("auth.rs"));
            assert!(grep_json.contains("main.rs"));

            let (rc, sym_json) = call_json(
                mc_find_symbols,
                &json!({ "root": dir, "query": "AuthEngine" }).to_string(),
            );
            assert_eq!(rc, 0);
            assert!(sym_json.contains("AuthEngine"));

            let (rc, map_json) = call_json(
                mc_repo_map,
                &json!({ "root": dir, "max_files": 20, "char_budget": 4000 }).to_string(),
            );
            assert_eq!(rc, 0);
            assert!(map_json.contains("verify_jwt_token"));

            let (rc, cb_json) = call_json(
                mc_codebase_search,
                &json!({ "root": dir, "query": "jwt token auth", "limit": 5 }).to_string(),
            );
            assert_eq!(rc, 0);
            assert!(cb_json.contains("auth.rs"));

            // Also verify C# class + method declaration extraction & exact line location
            fs::write(
                dir.join("Engine.cs"),
                "namespace Demo {\n  public class QuantumEngine {\n    public int ComputeOrbit(int x) { return x * 2; }\n  }\n}\n",
            )
            .unwrap();
            let (rc, cs_map) = call_json(
                mc_repo_map,
                &json!({ "root": dir, "max_files": 20, "char_budget": 4000 }).to_string(),
            );
            assert_eq!(rc, 0);
            assert!(cs_map.contains("QuantumEngine"));
            assert!(cs_map.contains("ComputeOrbit"));

            let (rc, cs_search) = call_json(
                mc_codebase_search,
                &json!({ "root": dir, "query": "ComputeOrbit", "limit": 5 }).to_string(),
            );
            assert_eq!(rc, 0);
            assert!(cs_search.contains("Engine.cs"), "cs_search={cs_search}");
            assert!(cs_search.contains("method ComputeOrbit (L3)"), "cs_search={cs_search}");
            assert!(cs_search.contains("\"line\":3"), "cs_search={cs_search}");
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_diff_and_merge3() {
        unsafe {
            let (rc, diff_json) = call_json(
                mc_diff_lines,
                &json!({ "old_text": "a\nb\nc\n", "new_text": "a\nb2\nc\nd\n" }).to_string(),
            );
            assert_eq!(rc, 0);
            assert!(diff_json.contains("\"added\":2"));
            assert!(diff_json.contains("\"removed\":1"));

            let (rc, m_json) = call_json(
                mc_merge3,
                &json!({
                    "base": "line1\nline2\nline3\n",
                    "ours": "line1-ours\nline2\nline3\n",
                    "theirs": "line1\nline2\nline3-theirs\n"
                })
                .to_string(),
            );
            assert_eq!(rc, 0);
            assert!(m_json.contains("line1-ours"));
            assert!(m_json.contains("line3-theirs"));
            assert!(m_json.contains("\"has_conflicts\":false"));
        }
    }

    #[test]
    fn test_streaming_sanitizer_and_redaction() {
        unsafe {
            let h = mc_sanitizer_new();
            let chunks = ["Hello <tho", "ught>secret plan</thou", "ght> world <tool_call>{}</tool_call>!"];
            let mut acc = String::new();
            for c in chunks {
                let mut p = ptr::null_mut();
                let mut l = 0;
                assert_eq!(mc_sanitizer_push(h, c.as_ptr(), c.len(), &mut p, &mut l), 0);
                if !p.is_null() && l > 0 {
                    acc.push_str(std::str::from_utf8(slice::from_raw_parts(p, l)).unwrap());
                    mc_free_buf(p, l);
                }
            }
            let mut p = ptr::null_mut();
            let mut l = 0;
            assert_eq!(mc_sanitizer_finish(h, &mut p, &mut l), 0);
            if !p.is_null() && l > 0 {
                acc.push_str(std::str::from_utf8(slice::from_raw_parts(p, l)).unwrap());
                mc_free_buf(p, l);
            }
            mc_sanitizer_free(h);
            assert_eq!(acc, "Hello  world !");

            let secret = "Authorization: Bearer supersecret123 sk-ant-api03-abcdefghijklmnopqrstuv";
            let (rc, red) = call_json(mc_redact_secrets, secret);
            assert_eq!(rc, 0);
            assert!(!red.contains("supersecret123"));
            assert!(!red.contains("abcdefghijklmnopqrstuv"));
        }
    }

    #[test]
    fn test_kernel_lifecycle_and_task_sync() {
        let dir = std::env::temp_dir().join(format!("mc_kernel_test_{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        unsafe {
            let (rc, created) = call_json(
                mc_kernel_dispatch,
                &json!({
                    "op": "create_run",
                    "run_id": "run-1",
                    "objective": "Ship Windows parity",
                    "workspace": dir,
                    "provider": "anthropic",
                    "model": "claude-sonnet-4-6"
                })
                .to_string(),
            );
            assert_eq!(rc, 0);
            assert!(created.contains("run-1"));

            let (rc, planned) = call_json(
                mc_kernel_dispatch,
                &json!({
                    "op": "set_plan",
                    "run_id": "run-1",
                    "nodes": [
                        { "id": "n1", "title": "Build core", "dependencies": [] },
                        { "id": "n2", "title": "Run tests", "dependencies": ["n1"] }
                    ]
                })
                .to_string(),
            );
            assert_eq!(rc, 0);
            assert!(planned.contains("\"next_node_id\":\"n1\""));
            assert!(dir.join(".microcode/task.md").exists());

            let (rc, obs) = call_json(
                mc_kernel_dispatch,
                &json!({
                    "op": "observe",
                    "run_id": "run-1",
                    "kind": "node_completed",
                    "node_id": "n1",
                    "success": true,
                    "made_progress": true
                })
                .to_string(),
            );
            assert_eq!(rc, 0);
            assert!(obs.contains("\"next_node_id\":\"n2\""));
        }
        let _ = fs::remove_dir_all(&dir);
    }
}
