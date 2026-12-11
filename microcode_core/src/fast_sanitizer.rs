//! O(tail) incremental streaming artifact sanitizer (parity with macOS
//! `StreamingArtifactSanitizer.swift`) and single-pass `RegexSet` secret redactor.

use regex::{Regex, RegexSet};
use std::sync::OnceLock;

const BLOCK_TAGS: [(&str, &str); 6] = [
    ("<thought>", "</thought>"),
    ("<think>", "</think>"),
    ("<tool_call>", "</tool_call>"),
    ("<function_calls>", "</function_calls>"),
    ("<|thought|>", "<|/thought|>"),
    ("<|tool_call|>", "<|/tool_call|>"),
];

const LINE_ARTIFACT_MARKERS: [&str; 3] = ["<|python_tag|>", "[TOOL_CALLS]", "<|im_end|>"];

/// Stateful incremental sanitizer that processes arbitrary streaming chunks in O(chunk_len)
/// amortized time without re-scanning the full accumulated response.
pub struct StreamSanitizer {
    pending: String,
    active_close_tag: Option<&'static str>,
}

impl StreamSanitizer {
    pub fn new() -> Self {
        Self {
            pending: String::with_capacity(256),
            active_close_tag: None,
        }
    }

    /// Push a newly arrived stream chunk and return the sanitized delta ready to append to UI.
    pub fn push(&mut self, chunk: &str) -> String {
        if chunk.is_empty() {
            return String::new();
        }
        self.pending.push_str(chunk);
        self.drain(false)
    }

    /// Flush any remaining buffered tail at end-of-stream.
    pub fn finish(&mut self) -> String {
        self.drain(true)
    }

    fn drain(&mut self, eof: bool) -> String {
        let mut out = String::new();
        loop {
            if let Some(close_tag) = self.active_close_tag {
                let lower = self.pending.to_ascii_lowercase();
                if let Some(pos) = lower.find(close_tag) {
                    let after = pos + close_tag.len();
                    self.pending.drain(..after);
                    self.active_close_tag = None;
                    continue;
                }
                if eof {
                    self.pending.clear();
                    self.active_close_tag = None;
                } else {
                    // Retain only enough tail to match a split close tag across chunk boundary
                    let keep = close_tag.len().saturating_sub(1);
                    if self.pending.len() > keep {
                        let drain_to = floor_char_boundary(&self.pending, self.pending.len() - keep);
                        self.pending.drain(..drain_to);
                    }
                }
                break;
            }

            // Look for earliest opening block tag or inline artifact marker
            let lower = self.pending.to_ascii_lowercase();
            let mut best_pos: Option<usize> = None;
            let mut best_tag_len: usize = 0;
            let mut best_close: Option<&'static str> = None;

            for (open, close) in BLOCK_TAGS {
                if let Some(p) = lower.find(open) {
                    if best_pos.map(|bp| p < bp).unwrap_or(true) {
                        best_pos = Some(p);
                        best_tag_len = open.len();
                        best_close = Some(close);
                    }
                }
            }

            for marker in LINE_ARTIFACT_MARKERS {
                if let Some(p) = self.pending.find(marker) {
                    if best_pos.map(|bp| p < bp).unwrap_or(true) {
                        best_pos = Some(p);
                        best_tag_len = marker.len();
                        best_close = None;
                    }
                }
            }

            if let Some(pos) = best_pos {
                out.push_str(&self.pending[..pos]);
                self.pending.drain(..pos + best_tag_len);
                self.active_close_tag = best_close;
                continue;
            }

            if eof {
                out.push_str(&self.pending);
                self.pending.clear();
                break;
            }

            // Emit safe prefix while keeping any potential partial `<` or `[` prefix
            let tail_hold = partial_marker_hold_len(&self.pending);
            let safe_len = self.pending.len().saturating_sub(tail_hold);
            if safe_len > 0 {
                let emit_to = floor_char_boundary(&self.pending, safe_len);
                out.push_str(&self.pending[..emit_to]);
                self.pending.drain(..emit_to);
            }
            break;
        }
        out
    }
}

fn floor_char_boundary(s: &str, mut idx: usize) -> usize {
    if idx >= s.len() {
        return s.len();
    }
    while idx > 0 && !s.is_char_boundary(idx) {
        idx -= 1;
    }
    idx
}

fn partial_marker_hold_len(s: &str) -> usize {
    let max_hold = 20usize.min(s.len());
    let start = floor_char_boundary(s, s.len() - max_hold);
    let tail = &s[start..];
    if let Some(lt) = tail.rfind('<') {
        return tail.len() - lt;
    }
    if let Some(lb) = tail.rfind('[') {
        return tail.len() - lb;
    }
    0
}

struct RedactEngine {
    set: RegexSet,
    rules: Vec<(Regex, &'static str)>,
}

fn redact_engine() -> &'static RedactEngine {
    static ENGINE: OnceLock<RedactEngine> = OnceLock::new();
    ENGINE.get_or_init(|| {
        let specs: [(&str, &str); 11] = [
            (r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----", "[REDACTED_PRIVATE_KEY]"),
            (r"\bsk-ant-[A-Za-z0-9_\-]{16,}\b", "[REDACTED_ANTHROPIC_KEY]"),
            (r"\bsk-(?:proj-|svcacct-)?[A-Za-z0-9_\-]{20,}\b", "[REDACTED_API_KEY]"),
            (r"\bAIza[0-9A-Za-z_\-]{30,}\b", "[REDACTED_GOOGLE_KEY]"),
            (r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b", "[REDACTED_GITHUB_TOKEN]"),
            (r"\bgithub_pat_[A-Za-z0-9_]{22,}\b", "[REDACTED_GITHUB_PAT]"),
            (r"\bAKIA[0-9A-Z]{16}\b", "[REDACTED_AWS_KEY]"),
            (r"(?i)(Authorization\s*:\s*Bearer\s+)[A-Za-z0-9._\-~+/]+=*", "${1}[REDACTED_TOKEN]"),
            (r"\beyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\b", "[REDACTED_JWT]"),
            (r"(?i)([?&](?:api_?key|key|token|access_token|secret)=)[^&\s]+", "${1}[REDACTED]"),
            (r"(https?://[^/\s:@]+:)[^@\s/]+(@)", "${1}[REDACTED]${2}"),
        ];
        let patterns: Vec<&str> = specs.iter().map(|(p, _)| *p).collect();
        let set = RegexSet::new(&patterns).expect("valid static redaction RegexSet");
        let rules = specs
            .iter()
            .map(|(p, r)| (Regex::new(p).expect("valid static redaction Regex"), *r))
            .collect();
        RedactEngine { set, rules }
    })
}

/// Fast single-pass secret redactor: checks `RegexSet` first so clean strings allocate zero times.
pub fn redact_secrets(input: &str) -> String {
    let eng = redact_engine();
    let matches = eng.set.matches(input);
    if !matches.matched_any() {
        return input.to_string();
    }
    let mut cur = input.to_string();
    for idx in matches.iter() {
        let (ref re, repl) = eng.rules[idx];
        cur = re.replace_all(&cur, repl).into_owned();
    }
    cur
}
