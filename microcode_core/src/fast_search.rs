//! Multi-core `.gitignore`-aware workspace search, glob, symbol discovery,
//! incremental mtime-cached RepoMap, and hybrid BM25 + symbol codebase search.

use ignore::WalkBuilder;
use regex::RegexBuilder;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock, RwLock};
use std::time::UNIX_EPOCH;

const MAX_FILE_BYTES: u64 = 4 * 1024 * 1024; // 4 MB
const MAX_INDEX_FILES: usize = 8_000;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GrepHit {
    pub file: String,
    pub line: u32,
    pub column: u32,
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SymbolHit {
    pub file: String,
    pub line: u32,
    pub kind: String,
    pub name: String,
    pub signature: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CodebaseHit {
    pub file: String,
    pub line: u32,
    pub score: f64,
    pub snippet: String,
    pub symbols: Vec<String>,
}

#[derive(Debug, Clone)]
struct CachedFileEntry {
    mtime_secs: u64,
    size: u64,
    symbols: Vec<SymbolHit>,
    term_freqs: HashMap<String, u32>,
    token_count: usize,
    lines_preview: Vec<String>,
}

#[derive(Default)]
struct WorkspaceCache {
    files: HashMap<String, CachedFileEntry>,
}

fn global_cache() -> &'static RwLock<HashMap<PathBuf, WorkspaceCache>> {
    static CACHE: OnceLock<RwLock<HashMap<PathBuf, WorkspaceCache>>> = OnceLock::new();
    CACHE.get_or_init(|| RwLock::new(HashMap::new()))
}

fn is_binary_sample(bytes: &[u8]) -> bool {
    let sample = &bytes[..bytes.len().min(4096)];
    sample.iter().any(|&b| b == 0)
}

fn should_skip_dir_name(name: &str) -> bool {
    matches!(
        name,
        ".git"
            | "node_modules"
            | "target"
            | ".build"
            | ".build_dist"
            | "dist"
            | "build"
            | "out"
            | "out-ci"
            | "out-dev"
            | "bin"
            | "obj"
            | "__pycache__"
            | ".venv"
            | "venv"
            | ".next"
            | ".nuxt"
            | ".swiftpm"
            | ".idea"
            | ".vs"
            | "DerivedData"
            | "Pods"
            | "vendor"
            | "Vendor"
    )
}

fn normalize_rel(root: &Path, path: &Path) -> String {
    let rel = path.strip_prefix(root).unwrap_or(path);
    rel.to_string_lossy().replace('\\', "/")
}

fn glob_match(pattern: &str, text: &str) -> bool {
    if pattern.is_empty() || pattern == "*" || pattern == "**" {
        return true;
    }
    let pat = pattern.replace('\\', "/").to_ascii_lowercase();
    let txt = text.replace('\\', "/").to_ascii_lowercase();
    let p_bytes = pat.as_bytes();
    let t_bytes = txt.as_bytes();
    glob_match_bytes(p_bytes, t_bytes)
}

fn glob_match_bytes(p: &[u8], t: &[u8]) -> bool {
    let (mut pi, mut ti) = (0usize, 0usize);
    let mut star_pi: Option<usize> = None;
    let mut star_ti: usize = 0;

    while ti < t.len() {
        if pi < p.len() && (p[pi] == b'?' || p[pi] == t[ti]) {
            pi += 1;
            ti += 1;
        } else if pi < p.len() && p[pi] == b'*' {
            while pi < p.len() && p[pi] == b'*' {
                pi += 1;
            }
            star_pi = Some(pi);
            star_ti = ti;
        } else if let Some(sp) = star_pi {
            star_ti += 1;
            ti = star_ti;
            pi = sp;
        } else {
            return false;
        }
    }
    while pi < p.len() && p[pi] == b'*' {
        pi += 1;
    }
    pi == p.len()
}

fn matches_include(rel: &str, include: Option<&str>) -> bool {
    let Some(inc) = include.map(str::trim).filter(|s| !s.is_empty()) else {
        return true;
    };
    let file_name = rel.rsplit('/').next().unwrap_or(rel);
    for raw in inc.split(|c| c == ',' || c == ';' || c == '|') {
        let pat = raw.trim();
        if pat.is_empty() {
            continue;
        }
        if pat.contains('/') {
            if glob_match(pat, rel) {
                return true;
            }
        } else if glob_match(pat, file_name) || glob_match(pat, rel) {
            return true;
        }
    }
    false
}

fn build_walker(root: &Path) -> WalkBuilder {
    let threads = std::thread::available_parallelism()
        .map(|n| n.get().min(12))
        .unwrap_or(4);
    let mut wb = WalkBuilder::new(root);
    wb.hidden(false)
        .git_ignore(true)
        .git_global(true)
        .git_exclude(true)
        .parents(true)
        .threads(threads)
        .filter_entry(|entry| {
            if entry.depth() == 0 {
                return true;
            }
            if entry.file_type().map(|ft| ft.is_dir()).unwrap_or(false) {
                if let Some(name) = entry.file_name().to_str() {
                    if should_skip_dir_name(name) {
                        return false;
                    }
                }
            }
            true
        });
    wb
}

/// Multi-core `.gitignore`-aware regex/literal grep across a workspace.
pub fn grep_workspace(
    root: &Path,
    pattern: &str,
    include: Option<&str>,
    case_sensitive: bool,
    is_regex: bool,
    max_results: usize,
) -> Result<Vec<GrepHit>, String> {
    if pattern.is_empty() {
        return Ok(Vec::new());
    }
    let cap = max_results.clamp(1, 5_000);
    let compiled = if is_regex {
        RegexBuilder::new(pattern)
            .case_insensitive(!case_sensitive)
            .size_limit(4 * 1024 * 1024)
            .build()
            .map_err(|e| format!("Invalid regex: {}", e))?
    } else {
        RegexBuilder::new(&regex::escape(pattern))
            .case_insensitive(!case_sensitive)
            .build()
            .map_err(|e| format!("Invalid pattern: {}", e))?
    };

    let hits: Arc<Mutex<Vec<GrepHit>>> = Arc::new(Mutex::new(Vec::new()));
    let root_owned = root.to_path_buf();
    let include_owned = include.map(|s| s.to_string());
    let re = Arc::new(compiled);

    build_walker(root).build_parallel().run(|| {
        let hits = Arc::clone(&hits);
        let root_owned = root_owned.clone();
        let include_owned = include_owned.clone();
        let re = Arc::clone(&re);
        Box::new(move |entry_res| {
            if let Ok(guard) = hits.lock() {
                if guard.len() >= cap {
                    return ignore::WalkState::Quit;
                }
            }
            let Ok(entry) = entry_res else {
                return ignore::WalkState::Continue;
            };
            if !entry.file_type().map(|ft| ft.is_file()).unwrap_or(false) {
                return ignore::WalkState::Continue;
            }
            let path = entry.path();
            let rel = normalize_rel(&root_owned, path);
            if !matches_include(&rel, include_owned.as_deref()) {
                return ignore::WalkState::Continue;
            }
            let Ok(meta) = entry.metadata() else {
                return ignore::WalkState::Continue;
            };
            if meta.len() == 0 || meta.len() > MAX_FILE_BYTES {
                return ignore::WalkState::Continue;
            }
            let Ok(bytes) = fs::read(path) else {
                return ignore::WalkState::Continue;
            };
            if is_binary_sample(&bytes) {
                return ignore::WalkState::Continue;
            }
            let text = String::from_utf8_lossy(&bytes);
            if !re.is_match(&text) {
                return ignore::WalkState::Continue;
            }
            let mut local_hits = Vec::new();
            for (idx, line) in text.lines().enumerate() {
                if let Some(m) = re.find(line) {
                    let trimmed: String = line.chars().take(320).collect();
                    local_hits.push(GrepHit {
                        file: rel.clone(),
                        line: (idx + 1) as u32,
                        column: (m.start() + 1) as u32,
                        text: trimmed,
                    });
                    if local_hits.len() >= 64 {
                        break;
                    }
                }
            }
            if !local_hits.is_empty() {
                if let Ok(mut guard) = hits.lock() {
                    for h in local_hits {
                        if guard.len() >= cap {
                            return ignore::WalkState::Quit;
                        }
                        guard.push(h);
                    }
                }
            }
            ignore::WalkState::Continue
        })
    });

    let mut out = hits.lock().map(|g| g.clone()).unwrap_or_default();
    out.sort_by(|a, b| a.file.cmp(&b.file).then(a.line.cmp(&b.line)));
    out.truncate(cap);
    Ok(out)
}

/// Multi-core `.gitignore`-aware file glob/search.
pub fn glob_files(root: &Path, pattern: &str, max_results: usize) -> Vec<String> {
    let cap = max_results.clamp(1, 20_000);
    let results: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let root_owned = root.to_path_buf();
    let pat = pattern.trim().to_string();
    let has_wild = pat.contains('*') || pat.contains('?');
    let pat_lower = pat.to_ascii_lowercase();

    build_walker(root).build_parallel().run(|| {
        let results = Arc::clone(&results);
        let root_owned = root_owned.clone();
        let pat = pat.clone();
        let pat_lower = pat_lower.clone();
        Box::new(move |entry_res| {
            if let Ok(guard) = results.lock() {
                if guard.len() >= cap {
                    return ignore::WalkState::Quit;
                }
            }
            let Ok(entry) = entry_res else {
                return ignore::WalkState::Continue;
            };
            if !entry.file_type().map(|ft| ft.is_file()).unwrap_or(false) {
                return ignore::WalkState::Continue;
            }
            let rel = normalize_rel(&root_owned, entry.path());
            let matched = if pat.is_empty() {
                true
            } else if has_wild {
                let file_name = rel.rsplit('/').next().unwrap_or(&rel);
                glob_match(&pat, &rel) || glob_match(&pat, file_name)
            } else {
                rel.to_ascii_lowercase().contains(&pat_lower)
            };
            if matched {
                if let Ok(mut guard) = results.lock() {
                    if guard.len() < cap {
                        guard.push(rel);
                    } else {
                        return ignore::WalkState::Quit;
                    }
                }
            }
            ignore::WalkState::Continue
        })
    });

    let mut out = results.lock().map(|g| g.clone()).unwrap_or_default();
    out.sort();
    out.truncate(cap);
    out
}

fn is_code_extension(ext: &str) -> bool {
    matches!(
        ext,
        "rs" | "swift"
            | "cs"
            | "ts"
            | "tsx"
            | "js"
            | "jsx"
            | "mjs"
            | "cjs"
            | "py"
            | "go"
            | "java"
            | "kt"
            | "kts"
            | "c"
            | "h"
            | "cc"
            | "cpp"
            | "hpp"
            | "m"
            | "mm"
            | "rb"
            | "php"
            | "dart"
            | "scala"
            | "ar"
            | "sql"
            | "sh"
            | "ps1"
    )
}

fn extract_symbols_from_text(rel: &str, text: &str) -> Vec<SymbolHit> {
    let mut syms = Vec::new();
    for (idx, raw_line) in text.lines().enumerate() {
        let trimmed = raw_line.trim_start();
        if trimmed.is_empty()
            || trimmed.starts_with("//")
            || trimmed.starts_with('#')
            || trimmed.starts_with("/*")
            || trimmed.starts_with('*')
        {
            continue;
        }
        if let Some((kind, name)) = parse_symbol_decl(trimmed) {
            syms.push(SymbolHit {
                file: rel.to_string(),
                line: (idx + 1) as u32,
                kind: kind.to_string(),
                name,
                signature: trimmed.chars().take(160).collect(),
            });
            if syms.len() >= 180 {
                break;
            }
        }
    }
    syms
}

fn parse_symbol_decl(line: &str) -> Option<(&'static str, String)> {
    // Strip common leading modifiers
    let mut rest = line;
    loop {
        let next = rest
            .strip_prefix("pub(crate) ")
            .or_else(|| rest.strip_prefix("pub(super) "))
            .or_else(|| rest.strip_prefix("pub "))
            .or_else(|| rest.strip_prefix("public "))
            .or_else(|| rest.strip_prefix("private "))
            .or_else(|| rest.strip_prefix("protected "))
            .or_else(|| rest.strip_prefix("internal "))
            .or_else(|| rest.strip_prefix("fileprivate "))
            .or_else(|| rest.strip_prefix("open "))
            .or_else(|| rest.strip_prefix("export "))
            .or_else(|| rest.strip_prefix("default "))
            .or_else(|| rest.strip_prefix("static "))
            .or_else(|| rest.strip_prefix("sealed "))
            .or_else(|| rest.strip_prefix("abstract "))
            .or_else(|| rest.strip_prefix("partial "))
            .or_else(|| rest.strip_prefix("final "))
            .or_else(|| rest.strip_prefix("override "))
            .or_else(|| rest.strip_prefix("virtual "))
            .or_else(|| rest.strip_prefix("async "))
            .or_else(|| rest.strip_prefix("unsafe "))
            .or_else(|| rest.strip_prefix("extern "))
            .or_else(|| rest.strip_prefix("readonly "))
            .or_else(|| rest.strip_prefix("nonisolated "))
            .or_else(|| rest.strip_prefix("mutating "));
        if let Some(stripped) = next {
            rest = stripped.trim_start();
        } else {
            break;
        }
    }

    let prefixes: [(&str, &str); 14] = [
        ("class ", "class"),
        ("struct ", "struct"),
        ("interface ", "interface"),
        ("protocol ", "protocol"),
        ("enum ", "enum"),
        ("trait ", "trait"),
        ("actor ", "actor"),
        ("record ", "record"),
        ("extension ", "extension"),
        ("impl ", "impl"),
        ("fn ", "fn"),
        ("func ", "func"),
        ("def ", "def"),
        ("function ", "function"),
    ];

    for (kw, kind) in prefixes {
        if let Some(after) = rest.strip_prefix(kw) {
            let after = after.trim_start();
            // Skip generics in `impl<T> Foo`
            let after = if kw == "impl " && after.starts_with('<') {
                after
                    .find('>')
                    .map(|i| after[i + 1..].trim_start())
                    .unwrap_or(after)
            } else {
                after
            };
            let ident: String = after
                .chars()
                .take_while(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '.')
                .collect();
            if ident.len() >= 2 && ident.chars().next().map(|c| c.is_ascii_alphabetic() || c == '_').unwrap_or(false) {
                return Some((kind, ident));
            }
        }
    }

    // TypeScript/JS `type Foo =` or `const Foo = (...) =>`
    if let Some(after) = rest.strip_prefix("type ") {
        let ident: String = after
            .trim_start()
            .chars()
            .take_while(|c| c.is_ascii_alphanumeric() || *c == '_')
            .collect();
        if ident.len() >= 2 {
            return Some(("type", ident));
        }
    }

    // Go `func (r *Recv) Name(`
    if let Some(after) = rest.strip_prefix("func (") {
        if let Some(close) = after.find(')') {
            let ident: String = after[close + 1..]
                .trim_start()
                .chars()
                .take_while(|c| c.is_ascii_alphanumeric() || *c == '_')
                .collect();
            if ident.len() >= 2 {
                return Some(("func", ident));
            }
        }
    }

    // C# / Java / C++ method declarations with at least one leading visibility/modifier:
    // e.g. `public int ComputeOrbit(int x) { ... }`, `private static async Task<string> FetchAsync<T>(...)`
    if rest.len() < line.len() {
        if let Some(paren_idx) = rest.find('(') {
            let before = rest[..paren_idx].trim_end();
            if !before.contains('=') && !before.contains(';') {
                let head = if before.ends_with('>') {
                    before
                        .rfind('<')
                        .map(|i| before[..i].trim_end())
                        .unwrap_or(before)
                } else {
                    before
                };
                let rev_ident: String = head
                    .chars()
                    .rev()
                    .take_while(|c| c.is_ascii_alphanumeric() || *c == '_')
                    .collect();
                let ident: String = rev_ident.chars().rev().collect();
                let prefix_before_ident = head[..head.len().saturating_sub(ident.len())].trim_end();
                let is_kw = matches!(
                    ident.as_str(),
                    "if" | "for"
                        | "foreach"
                        | "while"
                        | "switch"
                        | "catch"
                        | "return"
                        | "new"
                        | "lock"
                        | "using"
                        | "throw"
                        | "typeof"
                        | "sizeof"
                        | "nameof"
                        | "else"
                        | "where"
                        | "fixed"
                        | "checked"
                        | "unchecked"
                );
                if !is_kw
                    && ident.len() >= 2
                    && ident
                        .chars()
                        .next()
                        .map(|c| c.is_ascii_alphabetic() || c == '_')
                        .unwrap_or(false)
                    && !prefix_before_ident.is_empty()
                {
                    return Some(("method", ident));
                }
            }
        }
    }

    None
}

fn tokenize_identifiers(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    for ch in text.chars() {
        if ch.is_alphanumeric() || ch == '_' {
            cur.push(ch);
        } else if !cur.is_empty() {
            push_split_tokens(&cur, &mut out);
            cur.clear();
        }
    }
    if !cur.is_empty() {
        push_split_tokens(&cur, &mut out);
    }
    out
}

fn push_split_tokens(ident: &str, out: &mut Vec<String>) {
    let lower = ident.to_lowercase();
    if lower.len() >= 2 && lower.len() <= 64 {
        out.push(lower);
    }
    // Split snake_case and camelCase sub-tokens for high-recall code search
    let mut part = String::new();
    let mut prev_lower = false;
    for ch in ident.chars() {
        if ch == '_' {
            if part.len() >= 2 {
                out.push(part.to_lowercase());
            }
            part.clear();
            prev_lower = false;
        } else {
            if ch.is_uppercase() && prev_lower && part.len() >= 2 {
                out.push(part.to_lowercase());
                part.clear();
            }
            part.push(ch);
            prev_lower = ch.is_lowercase();
        }
    }
    if part.len() >= 2 && part.len() < ident.len() {
        out.push(part.to_lowercase());
    }
}

fn refresh_workspace_cache(root: &Path) -> Result<PathBuf, String> {
    let canonical = root.canonicalize().unwrap_or_else(|_| root.to_path_buf());
    let mut disk_files: Vec<(String, PathBuf, u64, u64)> = Vec::new();

    // Collect metadata in parallel
    let collected: Arc<Mutex<Vec<(String, PathBuf, u64, u64)>>> = Arc::new(Mutex::new(Vec::new()));
    let root_owned = canonical.clone();

    build_walker(&canonical).build_parallel().run(|| {
        let collected = Arc::clone(&collected);
        let root_owned = root_owned.clone();
        Box::new(move |entry_res| {
            let Ok(entry) = entry_res else {
                return ignore::WalkState::Continue;
            };
            if !entry.file_type().map(|ft| ft.is_file()).unwrap_or(false) {
                return ignore::WalkState::Continue;
            }
            let path = entry.path();
            let ext = path
                .extension()
                .and_then(|e| e.to_str())
                .map(|e| e.to_ascii_lowercase())
                .unwrap_or_default();
            if !is_code_extension(&ext) {
                return ignore::WalkState::Continue;
            }
            let Ok(meta) = entry.metadata() else {
                return ignore::WalkState::Continue;
            };
            let size = meta.len();
            if size == 0 || size > MAX_FILE_BYTES {
                return ignore::WalkState::Continue;
            }
            let mtime = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_secs())
                .unwrap_or(0);
            let rel = normalize_rel(&root_owned, path);
            if let Ok(mut guard) = collected.lock() {
                if guard.len() < MAX_INDEX_FILES {
                    guard.push((rel, path.to_path_buf(), mtime, size));
                } else {
                    return ignore::WalkState::Quit;
                }
            }
            ignore::WalkState::Continue
        })
    });

    if let Ok(mut guard) = collected.lock() {
        disk_files.append(&mut *guard);
    }

    // Determine which files changed since last cache snapshot
    let mut dirty: Vec<(String, PathBuf, u64, u64)> = Vec::new();
    let live_set: HashSet<String> = disk_files.iter().map(|(r, _, _, _)| r.clone()).collect();

    {
        let cache_map = global_cache().read().map_err(|e| e.to_string())?;
        if let Some(ws) = cache_map.get(&canonical) {
            for item in &disk_files {
                match ws.files.get(&item.0) {
                    Some(existing) if existing.mtime_secs == item.2 && existing.size == item.3 => {}
                    _ => dirty.push(item.clone()),
                }
            }
        } else {
            dirty = disk_files;
        }
    }

    // Parse only dirty files across CPU threads
    let mut parsed_updates: Vec<(String, CachedFileEntry)> = Vec::new();
    if !dirty.is_empty() {
        let num_threads = std::thread::available_parallelism()
            .map(|n| n.get().min(8))
            .unwrap_or(4);
        let chunk_size = (dirty.len() + num_threads - 1) / num_threads.max(1);
        let out_mutex: Mutex<Vec<(String, CachedFileEntry)>> = Mutex::new(Vec::with_capacity(dirty.len()));

        std::thread::scope(|s| {
            for chunk in dirty.chunks(chunk_size.max(1)) {
                let out_ref = &out_mutex;
                s.spawn(move || {
                    let mut local = Vec::with_capacity(chunk.len());
                    for (rel, path, mtime, size) in chunk {
                        let Ok(bytes) = fs::read(path) else {
                            continue;
                        };
                        if is_binary_sample(&bytes) {
                            continue;
                        }
                        let text = String::from_utf8_lossy(&bytes);
                        let symbols = extract_symbols_from_text(rel, &text);
                        let tokens = tokenize_identifiers(&text);
                        let token_count = tokens.len();
                        let mut tf: HashMap<String, u32> = HashMap::new();
                        for tok in tokens {
                            *tf.entry(tok).or_insert(0) += 1;
                        }
                        let lines_preview: Vec<String> =
                            text.lines().take(2000).map(|l| l.chars().take(240).collect()).collect();
                        local.push((
                            rel.clone(),
                            CachedFileEntry {
                                mtime_secs: *mtime,
                                size: *size,
                                symbols,
                                term_freqs: tf,
                                token_count,
                                lines_preview,
                            },
                        ));
                    }
                    if let Ok(mut guard) = out_ref.lock() {
                        guard.extend(local);
                    }
                });
            }
        });
        parsed_updates = out_mutex.into_inner().unwrap_or_default();
    }

    let mut cache_map = global_cache().write().map_err(|e| e.to_string())?;
    let ws = cache_map.entry(canonical.clone()).or_default();
    ws.files.retain(|k, _| live_set.contains(k));
    for (rel, entry) in parsed_updates {
        ws.files.insert(rel, entry);
    }
    Ok(canonical)
}

/// Find declarations matching `query` using the incremental multi-core cache.
pub fn find_symbols(root: &Path, query: &str, max_results: usize) -> Result<Vec<SymbolHit>, String> {
    let canonical = refresh_workspace_cache(root)?;
    let cap = max_results.clamp(1, 500);
    let q = query.trim().to_ascii_lowercase();

    let cache_map = global_cache().read().map_err(|e| e.to_string())?;
    let Some(ws) = cache_map.get(&canonical) else {
        return Ok(Vec::new());
    };

    let mut scored: Vec<(i32, SymbolHit)> = Vec::new();
    for entry in ws.files.values() {
        for sym in &entry.symbols {
            let nl = sym.name.to_ascii_lowercase();
            let rank = if q.is_empty() {
                1
            } else if nl == q {
                100
            } else if nl.starts_with(&q) {
                70
            } else if nl.contains(&q) {
                40
            } else {
                continue;
            };
            scored.push((rank, sym.clone()));
        }
    }

    scored.sort_by(|a, b| {
        b.0.cmp(&a.0)
            .then(a.1.file.cmp(&b.1.file))
            .then(a.1.line.cmp(&b.1.line))
    });
    Ok(scored.into_iter().take(cap).map(|(_, s)| s).collect())
}

/// Cross-file reference-ranked, token-budgeted RepoMap using the incremental cache.
pub fn build_repo_map(root: &Path, max_files: usize, char_budget: usize) -> Result<String, String> {
    let canonical = refresh_workspace_cache(root)?;
    let cache_map = global_cache().read().map_err(|e| e.to_string())?;
    let Some(ws) = cache_map.get(&canonical) else {
        return Ok(String::new());
    };

    // Count cross-file reference frequency for every defined symbol name
    let mut symbol_def_count: HashMap<String, usize> = HashMap::new();
    for entry in ws.files.values() {
        let mut seen = HashSet::new();
        for s in &entry.symbols {
            let k = s.name.to_ascii_lowercase();
            if seen.insert(k.clone()) {
                *symbol_def_count.entry(k).or_insert(0) += 1;
            }
        }
    }

    let mut global_refs: HashMap<String, u64> = HashMap::new();
    for entry in ws.files.values() {
        for (tok, freq) in &entry.term_freqs {
            if symbol_def_count.contains_key(tok) {
                *global_refs.entry(tok.clone()).or_insert(0) += *freq as u64;
            }
        }
    }

    let mut ranked_files: Vec<(u64, &String, &CachedFileEntry)> = ws
        .files
        .iter()
        .filter(|(_, e)| !e.symbols.is_empty())
        .map(|(rel, e)| {
            let mut score: u64 = e.symbols.len() as u64;
            for s in &e.symbols {
                let k = s.name.to_ascii_lowercase();
                score += global_refs.get(&k).copied().unwrap_or(0).min(200);
            }
            (score, rel, e)
        })
        .collect();

    ranked_files.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(b.1)));

    let file_cap = max_files.clamp(1, 500);
    let budget = char_budget.clamp(512, 120_000);
    let mut out = String::with_capacity(budget.min(32_768));
    out.push_str(&format!(
        "# RepoMap ({} indexed code files)\n",
        ws.files.len()
    ));

    for (_, rel, entry) in ranked_files.into_iter().take(file_cap) {
        let header = format!("\n{}\n", rel);
        if out.len() + header.len() > budget {
            break;
        }
        out.push_str(&header);
        for sym in entry.symbols.iter().take(24) {
            let line = format!("  L{}: {} {}\n", sym.line, sym.kind, sym.name);
            if out.len() + line.len() > budget {
                break;
            }
            out.push_str(&line);
        }
    }
    Ok(out)
}

/// Hybrid BM25 + symbol-boosted codebase search using the incremental cache.
pub fn codebase_search(
    root: &Path,
    query: &str,
    limit: usize,
) -> Result<Vec<CodebaseHit>, String> {
    let canonical = refresh_workspace_cache(root)?;
    let q_tokens = tokenize_identifiers(query);
    if q_tokens.is_empty() {
        return Ok(Vec::new());
    }
    let cap = limit.clamp(1, 100);

    let cache_map = global_cache().read().map_err(|e| e.to_string())?;
    let Some(ws) = cache_map.get(&canonical) else {
        return Ok(Vec::new());
    };

    let n_docs = ws.files.len().max(1) as f64;
    let avg_dl = (ws.files.values().map(|e| e.token_count).sum::<usize>() as f64 / n_docs).max(1.0);

    // Document frequency for each query token
    let unique_q: Vec<String> = {
        let mut s = HashSet::new();
        q_tokens.into_iter().filter(|t| s.insert(t.clone())).collect()
    };
    let mut df: HashMap<&str, f64> = HashMap::new();
    for q in &unique_q {
        let count = ws
            .files
            .values()
            .filter(|e| e.term_freqs.contains_key(q.as_str()))
            .count();
        df.insert(q.as_str(), count as f64);
    }

    let k1 = 1.5;
    let b = 0.75;
    let mut results: Vec<CodebaseHit> = Vec::new();

    for (rel, entry) in &ws.files {
        let dl = entry.token_count.max(1) as f64;
        let mut score = 0.0f64;

        // BM25 body score
        for q in &unique_q {
            if let Some(&tf_u32) = entry.term_freqs.get(q.as_str()) {
                let tf = tf_u32 as f64;
                let doc_freq = df.get(q.as_str()).copied().unwrap_or(0.0);
                let idf = ((n_docs - doc_freq + 0.5) / (doc_freq + 0.5) + 1.0).ln();
                score += idf * ((tf * (k1 + 1.0)) / (tf + k1 * (1.0 - b + b * (dl / avg_dl))));
            }
        }

        // Path & symbol boost
        let rel_lower = rel.to_ascii_lowercase();
        for q in &unique_q {
            if rel_lower.contains(q.as_str()) {
                score += 2.5;
            }
        }
        let mut matched_syms = Vec::new();
        let mut best_line: u32 = 1;
        for sym in &entry.symbols {
            let sl = sym.name.to_ascii_lowercase();
            let mut hit_sym = false;
            for q in &unique_q {
                if sl == *q {
                    score += 6.0;
                    hit_sym = true;
                } else if sl.contains(q.as_str()) {
                    score += 3.0;
                    hit_sym = true;
                }
            }
            if hit_sym {
                if matched_syms.is_empty() {
                    best_line = sym.line;
                }
                if matched_syms.len() < 6 {
                    matched_syms.push(format!("{} {} (L{})", sym.kind, sym.name, sym.line));
                }
            }
        }

        if score <= 0.01 {
            continue;
        }

        // Find best matching line snippet if no symbol matched directly
        let mut snippet = String::new();
        if best_line == 1 {
            for (i, line) in entry.lines_preview.iter().enumerate() {
                let ll = line.to_ascii_lowercase();
                if unique_q.iter().any(|q| ll.contains(q.as_str())) {
                    best_line = (i + 1) as u32;
                    break;
                }
            }
        }
        let start = best_line.saturating_sub(2) as usize;
        let end = (start + 5).min(entry.lines_preview.len());
        if start < end {
            snippet = entry.lines_preview[start..end].join("\n");
        }

        results.push(CodebaseHit {
            file: rel.clone(),
            line: best_line,
            score: (score * 1000.0).round() / 1000.0,
            snippet,
            symbols: matched_syms,
        });
    }

    results.sort_by(|a, b| {
        b.score
            .partial_cmp(&a.score)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(a.file.cmp(&b.file))
    });
    results.truncate(cap);
    Ok(results)
}
