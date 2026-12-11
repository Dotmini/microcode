//! High-speed prefix/suffix-trimmed Myers line diff and pure-Rust 3-way merge
//! (eliminates O(D^2) managed arrays and `git.exe merge-file` process spawns on Windows).

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DiffOp {
    /// "equal", "delete", or "insert"
    pub op: String,
    pub old_line: u32,
    pub new_line: u32,
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DiffOutput {
    pub ops: Vec<DiffOp>,
    pub added: u32,
    pub removed: u32,
    pub unified: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Merge3Output {
    pub merged: String,
    pub has_conflicts: bool,
    pub conflict_count: u32,
}

fn split_lines(s: &str) -> Vec<&str> {
    if s.is_empty() {
        return Vec::new();
    }
    let mut lines: Vec<&str> = s.split('\n').collect();
    for l in &mut lines {
        if let Some(stripped) = l.strip_suffix('\r') {
            *l = stripped;
        }
    }
    lines
}

/// Myers shortest edit script with common prefix/suffix trimming and bounded fallback.
pub fn diff_lines(old_text: &str, new_text: &str, max_edit_dist: usize) -> DiffOutput {
    let a = split_lines(old_text);
    let b = split_lines(new_text);

    // Trim matching prefix
    let mut prefix = 0usize;
    while prefix < a.len() && prefix < b.len() && a[prefix] == b[prefix] {
        prefix += 1;
    }

    // Trim matching suffix
    let mut suffix = 0usize;
    while suffix + prefix < a.len()
        && suffix + prefix < b.len()
        && a[a.len() - 1 - suffix] == b[b.len() - 1 - suffix]
    {
        suffix += 1;
    }

    let a_mid = &a[prefix..a.len() - suffix];
    let b_mid = &b[prefix..b.len() - suffix];

    let mut ops: Vec<DiffOp> = Vec::with_capacity(a.len().max(b.len()) + 8);
    let mut added: u32 = 0;
    let mut removed: u32 = 0;

    for i in 0..prefix {
        ops.push(DiffOp {
            op: "equal".into(),
            old_line: (i + 1) as u32,
            new_line: (i + 1) as u32,
            text: a[i].to_string(),
        });
    }

    let mid_ops = myers_mid(a_mid, b_mid, prefix, max_edit_dist.clamp(256, 8_192));
    for op in mid_ops {
        if op.op == "insert" {
            added += 1;
        } else if op.op == "delete" {
            removed += 1;
        }
        ops.push(op);
    }

    let a_tail = a.len() - suffix;
    let b_tail = b.len() - suffix;
    for i in 0..suffix {
        ops.push(DiffOp {
            op: "equal".into(),
            old_line: (a_tail + i + 1) as u32,
            new_line: (b_tail + i + 1) as u32,
            text: a[a_tail + i].to_string(),
        });
    }

    let unified = format_unified(&ops, 3);
    DiffOutput {
        ops,
        added,
        removed,
        unified,
    }
}

fn myers_mid(a: &[&str], b: &[&str], base_offset: usize, max_d_cap: usize) -> Vec<DiffOp> {
    let n = a.len();
    let m = b.len();
    if n == 0 && m == 0 {
        return Vec::new();
    }
    if n == 0 {
        return b
            .iter()
            .enumerate()
            .map(|(j, t)| DiffOp {
                op: "insert".into(),
                old_line: 0,
                new_line: (base_offset + j + 1) as u32,
                text: (*t).to_string(),
            })
            .collect();
    }
    if m == 0 {
        return a
            .iter()
            .enumerate()
            .map(|(i, t)| DiffOp {
                op: "delete".into(),
                old_line: (base_offset + i + 1) as u32,
                new_line: 0,
                text: (*t).to_string(),
            })
            .collect();
    }

    let max_d = (n + m).min(max_d_cap);
    let offset = max_d as isize;
    let width = 2 * max_d + 1;
    let mut v = vec![0isize; width];
    let mut trace: Vec<Vec<isize>> = Vec::new();

    let mut found_d: Option<usize> = None;
    'outer: for d in 0..=max_d {
        trace.push(v.clone());
        let d_i = d as isize;
        let mut k = -d_i;
        while k <= d_i {
            let idx = (k + offset) as usize;
            let mut x = if k == -d_i || (k != d_i && v[idx - 1] < v[idx + 1]) {
                v[idx + 1]
            } else {
                v[idx - 1] + 1
            };
            let mut y = x - k;
            while (x as usize) < n && (y as usize) < m && a[x as usize] == b[y as usize] {
                x += 1;
                y += 1;
            }
            v[idx] = x;
            if (x as usize) >= n && (y as usize) >= m {
                found_d = Some(d);
                break 'outer;
            }
            k += 2;
        }
    }

    let Some(end_d) = found_d else {
        // Edit distance exceeded bound: emit clean delete-then-insert block
        let mut fallback = Vec::with_capacity(n + m);
        for (i, t) in a.iter().enumerate() {
            fallback.push(DiffOp {
                op: "delete".into(),
                old_line: (base_offset + i + 1) as u32,
                new_line: 0,
                text: (*t).to_string(),
            });
        }
        for (j, t) in b.iter().enumerate() {
            fallback.push(DiffOp {
                op: "insert".into(),
                old_line: 0,
                new_line: (base_offset + j + 1) as u32,
                text: (*t).to_string(),
            });
        }
        return fallback;
    };

    // Backtrack
    let mut rev_ops: Vec<DiffOp> = Vec::with_capacity(n + m);
    let mut x = n as isize;
    let mut y = m as isize;

    for d in (1..=end_d).rev() {
        let prev_v = &trace[d];
        let k = x - y;
        let d_i = d as isize;
        let idx = (k + offset) as usize;
        let prev_k = if k == -d_i || (k != d_i && prev_v[idx - 1] < prev_v[idx + 1]) {
            k + 1
        } else {
            k - 1
        };
        let prev_x = prev_v[(prev_k + offset) as usize];
        let prev_y = prev_x - prev_k;

        while x > prev_x && y > prev_y {
            x -= 1;
            y -= 1;
            rev_ops.push(DiffOp {
                op: "equal".into(),
                old_line: (base_offset + x as usize + 1) as u32,
                new_line: (base_offset + y as usize + 1) as u32,
                text: a[x as usize].to_string(),
            });
        }

        if x == prev_x {
            y -= 1;
            rev_ops.push(DiffOp {
                op: "insert".into(),
                old_line: 0,
                new_line: (base_offset + y as usize + 1) as u32,
                text: b[y as usize].to_string(),
            });
        } else {
            x -= 1;
            rev_ops.push(DiffOp {
                op: "delete".into(),
                old_line: (base_offset + x as usize + 1) as u32,
                new_line: 0,
                text: a[x as usize].to_string(),
            });
        }
    }

    while x > 0 && y > 0 {
        x -= 1;
        y -= 1;
        rev_ops.push(DiffOp {
            op: "equal".into(),
            old_line: (base_offset + x as usize + 1) as u32,
            new_line: (base_offset + y as usize + 1) as u32,
            text: a[x as usize].to_string(),
        });
    }

    rev_ops.reverse();
    rev_ops
}

fn format_unified(ops: &[DiffOp], ctx: usize) -> String {
    let changed: Vec<usize> = ops
        .iter()
        .enumerate()
        .filter(|(_, o)| o.op != "equal")
        .map(|(i, _)| i)
        .collect();
    if changed.is_empty() {
        return String::new();
    }

    let mut hunks: Vec<(usize, usize)> = Vec::new();
    for idx in changed {
        let start = idx.saturating_sub(ctx);
        let end = (idx + ctx + 1).min(ops.len());
        if let Some(last) = hunks.last_mut() {
            if start <= last.1 {
                last.1 = last.1.max(end);
                continue;
            }
        }
        hunks.push((start, end));
    }

    let mut out = String::new();
    for (start, end) in hunks {
        let slice = &ops[start..end];
        let old_start = slice
            .iter()
            .find(|o| o.old_line > 0)
            .map(|o| o.old_line)
            .unwrap_or(1);
        let new_start = slice
            .iter()
            .find(|o| o.new_line > 0)
            .map(|o| o.new_line)
            .unwrap_or(1);
        let old_count = slice.iter().filter(|o| o.op != "insert").count();
        let new_count = slice.iter().filter(|o| o.op != "delete").count();
        out.push_str(&format!(
            "@@ -{},{} +{},{} @@\n",
            old_start, old_count, new_start, new_count
        ));
        for o in slice {
            let prefix = match o.op.as_str() {
                "insert" => '+',
                "delete" => '-',
                _ => ' ',
            };
            out.push(prefix);
            out.push_str(&o.text);
            out.push('\n');
        }
    }
    out
}

#[derive(Debug, Clone)]
struct EditRegion {
    base_start: usize,
    base_end: usize,
    replacement: Vec<String>,
}

fn extract_edit_regions(base: &[&str], side: &[&str]) -> Vec<EditRegion> {
    let diff = diff_lines(&base.join("\n"), &side.join("\n"), 4096);
    let mut regions: Vec<EditRegion> = Vec::new();
    let mut base_pos = 0usize;
    let mut i = 0usize;

    while i < diff.ops.len() {
        if diff.ops[i].op == "equal" {
            base_pos += 1;
            i += 1;
            continue;
        }
        let start = base_pos;
        let mut replacement = Vec::new();
        while i < diff.ops.len() && diff.ops[i].op != "equal" {
            if diff.ops[i].op == "delete" {
                base_pos += 1;
            } else if diff.ops[i].op == "insert" {
                replacement.push(diff.ops[i].text.clone());
            }
            i += 1;
        }
        regions.push(EditRegion {
            base_start: start,
            base_end: base_pos,
            replacement,
        });
    }
    regions
}

/// Pure-Rust 3-way merge (`base`, `ours`, `theirs`).
/// When `prefer_theirs` is true, conflicting hunks resolve cleanly to `theirs`
/// (matching `git merge-file --theirs` semantics without spawning `git.exe`).
pub fn merge3(
    base_text: &str,
    ours_text: &str,
    theirs_text: &str,
    prefer_theirs: bool,
) -> Merge3Output {
    if ours_text == theirs_text {
        return Merge3Output {
            merged: ours_text.to_string(),
            has_conflicts: false,
            conflict_count: 0,
        };
    }
    if base_text == ours_text {
        return Merge3Output {
            merged: theirs_text.to_string(),
            has_conflicts: false,
            conflict_count: 0,
        };
    }
    if base_text == theirs_text {
        return Merge3Output {
            merged: ours_text.to_string(),
            has_conflicts: false,
            conflict_count: 0,
        };
    }

    let line_ending = if ours_text.contains("\r\n") { "\r\n" } else { "\n" };
    let trailing_nl = ours_text.ends_with('\n') || theirs_text.ends_with('\n');

    let base = split_lines(base_text);
    let ours = split_lines(ours_text);
    let theirs = split_lines(theirs_text);

    let r_ours = extract_edit_regions(&base, &ours);
    let r_theirs = extract_edit_regions(&base, &theirs);

    let mut out_lines: Vec<String> = Vec::with_capacity(base.len() + 16);
    let mut base_idx = 0usize;
    let mut oi = 0usize;
    let mut ti = 0usize;
    let mut conflicts: u32 = 0;

    while oi < r_ours.len() || ti < r_theirs.len() {
        let next_o = r_ours.get(oi);
        let next_t = r_theirs.get(ti);

        match (next_o, next_t) {
            (Some(o), Some(t)) => {
                // Non-overlapping: ours comes strictly before theirs
                if o.base_end < t.base_start || (o.base_end == t.base_start && o.base_start < t.base_start) {
                    while base_idx < o.base_start {
                        out_lines.push(base[base_idx].to_string());
                        base_idx += 1;
                    }
                    out_lines.extend(o.replacement.iter().cloned());
                    base_idx = o.base_end;
                    oi += 1;
                } else if t.base_end < o.base_start || (t.base_end == o.base_start && t.base_start < o.base_start) {
                    while base_idx < t.base_start {
                        out_lines.push(base[base_idx].to_string());
                        base_idx += 1;
                    }
                    out_lines.extend(t.replacement.iter().cloned());
                    base_idx = t.base_end;
                    ti += 1;
                } else {
                    // Overlapping region: expand span to include all overlapping edits on both sides
                    let span_start = o.base_start.min(t.base_start);
                    let mut span_end = o.base_end.max(t.base_end);
                    let o_start = oi;
                    let t_start = ti;
                    oi += 1;
                    ti += 1;
                    loop {
                        let mut grew = false;
                        while oi < r_ours.len() && r_ours[oi].base_start <= span_end {
                            span_end = span_end.max(r_ours[oi].base_end);
                            oi += 1;
                            grew = true;
                        }
                        while ti < r_theirs.len() && r_theirs[ti].base_start <= span_end {
                            span_end = span_end.max(r_theirs[ti].base_end);
                            ti += 1;
                            grew = true;
                        }
                        if !grew {
                            break;
                        }
                    }

                    while base_idx < span_start {
                        out_lines.push(base[base_idx].to_string());
                        base_idx += 1;
                    }

                    let ours_chunk = apply_regions_to_span(&base, span_start, span_end, &r_ours[o_start..oi]);
                    let theirs_chunk = apply_regions_to_span(&base, span_start, span_end, &r_theirs[t_start..ti]);

                    if ours_chunk == theirs_chunk {
                        out_lines.extend(ours_chunk);
                    } else if prefer_theirs {
                        out_lines.extend(theirs_chunk);
                    } else {
                        conflicts += 1;
                        out_lines.push("<<<<<<< ours".to_string());
                        out_lines.extend(ours_chunk);
                        out_lines.push("=======".to_string());
                        out_lines.extend(theirs_chunk);
                        out_lines.push(">>>>>>> theirs".to_string());
                    }
                    base_idx = span_end;
                }
            }
            (Some(o), None) => {
                while base_idx < o.base_start {
                    out_lines.push(base[base_idx].to_string());
                    base_idx += 1;
                }
                out_lines.extend(o.replacement.iter().cloned());
                base_idx = o.base_end;
                oi += 1;
            }
            (None, Some(t)) => {
                while base_idx < t.base_start {
                    out_lines.push(base[base_idx].to_string());
                    base_idx += 1;
                }
                out_lines.extend(t.replacement.iter().cloned());
                base_idx = t.base_end;
                ti += 1;
            }
            (None, None) => break,
        }
    }

    while base_idx < base.len() {
        out_lines.push(base[base_idx].to_string());
        base_idx += 1;
    }

    let mut merged = out_lines.join(line_ending);
    if trailing_nl && !merged.is_empty() && !merged.ends_with('\n') {
        merged.push_str(line_ending);
    }

    Merge3Output {
        merged,
        has_conflicts: conflicts > 0,
        conflict_count: conflicts,
    }
}

fn apply_regions_to_span(
    base: &[&str],
    span_start: usize,
    span_end: usize,
    regions: &[EditRegion],
) -> Vec<String> {
    let mut out = Vec::new();
    let mut pos = span_start;
    for r in regions {
        while pos < r.base_start {
            out.push(base[pos].to_string());
            pos += 1;
        }
        out.extend(r.replacement.iter().cloned());
        pos = r.base_end;
    }
    while pos < span_end {
        out.push(base[pos].to_string());
        pos += 1;
    }
    out
}
