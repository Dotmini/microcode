//! In-process Durable Agent Kernel State Machine (pure-Rust port of `backend/src/agent_kernel.rs`).
//!
//! Runs directly inside `microcode_core.dll` with 0ms IPC latency and zero HTTP/daemon overhead:
//! - 12 RunStates & 8 PlanNodeStates with DAG dependency scheduling
//! - Bounded event history (64) & fingerprint cycle detection (24)
//! - Repeat-replan escalation, exponential retry backoff, atomic `.microcode/task.md` sync

use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{OnceLock, RwLock};
use std::time::{SystemTime, UNIX_EPOCH};
use uuid::Uuid;

const MAX_RESIDENT_RUNS: usize = 64;
const MAX_RECENT_EVENTS: usize = 64;
const MAX_RECENT_FINGERPRINTS: usize = 24;
const REPEAT_REPLAN_THRESHOLD: usize = 3;
const MAX_REPLANS_WITHOUT_PROGRESS: u32 = 8;
const MAX_RETRY_DELAY_MS: u64 = 30_000;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum RunState {
    Queued,
    Planning,
    Ready,
    WaitingModel,
    Executing,
    Observing,
    Verifying,
    Replanning,
    WaitingRetry,
    Blocked,
    Completed,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum PlanNodeState {
    Pending,
    Ready,
    Running,
    Verifying,
    Completed,
    Failed,
    Blocked,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlanNode {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub dependencies: Vec<String>,
    #[serde(default)]
    pub verification: String,
    #[serde(default)]
    pub required_tools: Vec<String>,
    #[serde(default)]
    pub owner: Option<String>,
    #[serde(default = "default_pending")]
    pub state: PlanNodeState,
    #[serde(default)]
    pub attempts: u32,
}

fn default_pending() -> PlanNodeState {
    PlanNodeState::Pending
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KernelEvent {
    pub sequence: u64,
    pub at_ms: u64,
    pub kind: String,
    #[serde(default)]
    pub node_id: Option<String>,
    #[serde(default)]
    pub tool_name: Option<String>,
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub success: Option<bool>,
    #[serde(default)]
    pub made_progress: bool,
    #[serde(default)]
    pub fingerprint: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentRun {
    pub id: String,
    #[serde(default)]
    pub parent_run_id: Option<String>,
    pub objective: String,
    pub workspace: String,
    pub provider: String,
    pub model: String,
    pub state: RunState,
    pub created_at_ms: u64,
    pub updated_at_ms: u64,
    #[serde(default)]
    pub plan: Vec<PlanNode>,
    #[serde(default)]
    pub recent_events: VecDeque<KernelEvent>,
    #[serde(default)]
    pub recent_fingerprints: VecDeque<String>,
    #[serde(default)]
    pub sequence: u64,
    #[serde(default)]
    pub retry_attempt: u32,
    #[serde(default)]
    pub no_progress_streak: u32,
    #[serde(default)]
    pub error_streak: u32,
    #[serde(default)]
    pub replans_without_progress: u32,
    #[serde(default)]
    pub last_error: Option<String>,
    #[serde(default)]
    pub terminal_reason: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KernelDecision {
    pub action: String,
    pub state: RunState,
    pub next_node_id: Option<String>,
    pub retry_delay_ms: u64,
    pub reason: String,
    pub run: AgentRun,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum KernelCommand {
    CreateRun {
        #[serde(default)]
        run_id: Option<String>,
        #[serde(default)]
        parent_run_id: Option<String>,
        objective: String,
        #[serde(default)]
        workspace: String,
        #[serde(default)]
        provider: String,
        #[serde(default)]
        model: String,
    },
    GetRun {
        run_id: String,
    },
    ListRuns,
    SetPlan {
        run_id: String,
        nodes: Vec<PlanNode>,
    },
    Observe {
        run_id: String,
        kind: String,
        #[serde(default)]
        node_id: Option<String>,
        #[serde(default)]
        tool_name: Option<String>,
        #[serde(default)]
        summary: String,
        #[serde(default)]
        success: Option<bool>,
        #[serde(default)]
        made_progress: bool,
        #[serde(default)]
        fingerprint: Option<String>,
        #[serde(default)]
        recoverable_error: bool,
    },
    Cancel {
        run_id: String,
        #[serde(default)]
        reason: Option<String>,
    },
}

#[derive(Default)]
struct KernelStore {
    runs: HashMap<String, AgentRun>,
    order: VecDeque<String>,
}

fn store() -> &'static RwLock<KernelStore> {
    static STORE: OnceLock<RwLock<KernelStore>> = OnceLock::new();
    STORE.get_or_init(|| RwLock::new(KernelStore::default()))
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn refresh_plan_readiness(plan: &mut [PlanNode]) -> Option<String> {
    let completed: HashSet<String> = plan
        .iter()
        .filter(|n| n.state == PlanNodeState::Completed)
        .map(|n| n.id.clone())
        .collect();
    let mut next_ready = None;
    for node in plan.iter_mut() {
        if node.state == PlanNodeState::Pending {
            let deps_met = node.dependencies.iter().all(|d| completed.contains(d));
            if deps_met {
                node.state = PlanNodeState::Ready;
            }
        }
        if next_ready.is_none()
            && matches!(node.state, PlanNodeState::Running | PlanNodeState::Ready)
        {
            next_ready = Some(node.id.clone());
        }
    }
    next_ready
}

fn sync_task_markdown(run: &AgentRun) {
    if run.workspace.trim().is_empty() || run.plan.is_empty() {
        return;
    }
    let dir = Path::new(&run.workspace).join(".microcode");
    if fs::create_dir_all(&dir).is_err() {
        return;
    }
    let target = dir.join("task.md");
    let tmp = PathBuf::from(format!("{}.tmp.{}", target.display(), Uuid::new_v4()));

    let mut md = String::new();
    md.push_str(&format!("# Task: {}\n\n", run.objective.trim()));
    md.push_str(&format!("- Run ID: `{}`\n", run.id));
    md.push_str(&format!("- State: `{:?}`\n\n", run.state));
    md.push_str("## Checklist\n");
    for node in &run.plan {
        let box_str = match node.state {
            PlanNodeState::Completed => "[x]",
            PlanNodeState::Running | PlanNodeState::Verifying => "[/]",
            PlanNodeState::Failed | PlanNodeState::Blocked | PlanNodeState::Cancelled => "[!]",
            PlanNodeState::Pending | PlanNodeState::Ready => "[ ]",
        };
        md.push_str(&format!("- {} **{}** (`{}`)\n", box_str, node.title, node.id));
    }

    if fs::write(&tmp, md).is_ok() {
        let _ = fs::rename(&tmp, &target).or_else(|_| {
            let _ = fs::remove_file(&target);
            fs::rename(&tmp, &target)
        });
    }
}

pub fn dispatch(cmd: KernelCommand) -> Result<serde_json::Value, String> {
    match cmd {
        KernelCommand::CreateRun {
            run_id,
            parent_run_id,
            objective,
            workspace,
            provider,
            model,
        } => {
            let id = run_id
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| Uuid::new_v4().to_string());
            let ts = now_ms();
            let run = AgentRun {
                id: id.clone(),
                parent_run_id,
                objective,
                workspace,
                provider,
                model,
                state: RunState::Planning,
                created_at_ms: ts,
                updated_at_ms: ts,
                plan: Vec::new(),
                recent_events: VecDeque::new(),
                recent_fingerprints: VecDeque::new(),
                sequence: 0,
                retry_attempt: 0,
                no_progress_streak: 0,
                error_streak: 0,
                replans_without_progress: 0,
                last_error: None,
                terminal_reason: None,
            };

            let mut guard = store().write().map_err(|e| e.to_string())?;
            guard.runs.insert(id.clone(), run.clone());
            guard.order.retain(|x| x != &id);
            guard.order.push_back(id);
            while guard.order.len() > MAX_RESIDENT_RUNS {
                if let Some(evict) = guard.order.pop_front() {
                    guard.runs.remove(&evict);
                }
            }
            serde_json::to_value(run).map_err(|e| e.to_string())
        }

        KernelCommand::GetRun { run_id } => {
            let guard = store().read().map_err(|e| e.to_string())?;
            let run = guard
                .runs
                .get(&run_id)
                .cloned()
                .ok_or_else(|| format!("Run not found: {}", run_id))?;
            serde_json::to_value(run).map_err(|e| e.to_string())
        }

        KernelCommand::ListRuns => {
            let guard = store().read().map_err(|e| e.to_string())?;
            let list: Vec<AgentRun> = guard
                .order
                .iter()
                .rev()
                .filter_map(|id| guard.runs.get(id).cloned())
                .collect();
            serde_json::to_value(list).map_err(|e| e.to_string())
        }

        KernelCommand::SetPlan { run_id, mut nodes } => {
            let mut guard = store().write().map_err(|e| e.to_string())?;
            let run = guard
                .runs
                .get_mut(&run_id)
                .ok_or_else(|| format!("Run not found: {}", run_id))?;
            let next_node = refresh_plan_readiness(&mut nodes);
            run.plan = nodes;
            run.state = if next_node.is_some() {
                RunState::Ready
            } else {
                RunState::Completed
            };
            run.updated_at_ms = now_ms();
            sync_task_markdown(run);
            let decision = KernelDecision {
                action: if next_node.is_some() {
                    "execute_next".into()
                } else {
                    "complete".into()
                },
                state: run.state.clone(),
                next_node_id: next_node,
                retry_delay_ms: 0,
                reason: "Plan updated".into(),
                run: run.clone(),
            };
            serde_json::to_value(decision).map_err(|e| e.to_string())
        }

        KernelCommand::Observe {
            run_id,
            kind,
            node_id,
            tool_name,
            summary,
            success,
            made_progress,
            fingerprint,
            recoverable_error,
        } => {
            let mut guard = store().write().map_err(|e| e.to_string())?;
            let run = guard
                .runs
                .get_mut(&run_id)
                .ok_or_else(|| format!("Run not found: {}", run_id))?;

            run.sequence += 1;
            run.updated_at_ms = now_ms();

            let event = KernelEvent {
                sequence: run.sequence,
                at_ms: run.updated_at_ms,
                kind: kind.clone(),
                node_id: node_id.clone(),
                tool_name,
                summary: summary.chars().take(2000).collect(),
                success,
                made_progress,
                fingerprint: fingerprint.clone(),
            };
            run.recent_events.push_back(event);
            while run.recent_events.len() > MAX_RECENT_EVENTS {
                run.recent_events.pop_front();
            }

            let mut repeat_count = 0usize;
            if let Some(fp) = fingerprint {
                run.recent_fingerprints.push_back(fp.clone());
                while run.recent_fingerprints.len() > MAX_RECENT_FINGERPRINTS {
                    run.recent_fingerprints.pop_front();
                }
                repeat_count = run.recent_fingerprints.iter().filter(|x| *x == &fp).count();
            }

            // Update targeted plan node state if referenced
            if let Some(ref nid) = node_id {
                if let Some(node) = run.plan.iter_mut().find(|n| &n.id == nid) {
                    node.attempts += 1;
                    match success {
                        Some(true) if kind == "node_completed" || kind == "verify_passed" => {
                            node.state = PlanNodeState::Completed;
                        }
                        Some(false) if !recoverable_error => {
                            node.state = PlanNodeState::Failed;
                        }
                        _ => {
                            if node.state == PlanNodeState::Ready || node.state == PlanNodeState::Pending {
                                node.state = PlanNodeState::Running;
                            }
                        }
                    }
                }
            }

            if made_progress {
                run.no_progress_streak = 0;
                run.error_streak = 0;
                run.retry_attempt = 0;
                run.replans_without_progress = 0;
            } else {
                run.no_progress_streak += 1;
            }

            let mut action = "continue".to_string();
            let mut retry_delay_ms = 0u64;
            let mut reason = "Progress recorded".to_string();

            if success == Some(false) {
                run.error_streak += 1;
                run.last_error = Some(summary.clone());
                if recoverable_error {
                    run.retry_attempt += 1;
                    retry_delay_ms = (500u64.saturating_mul(1u64 << run.retry_attempt.min(6)))
                        .min(MAX_RETRY_DELAY_MS);
                    run.state = RunState::WaitingRetry;
                    action = "retry".into();
                    reason = format!("Recoverable error; retry #{}", run.retry_attempt);
                } else {
                    run.replans_without_progress += 1;
                    run.state = RunState::Replanning;
                    action = "replan".into();
                    reason = "Non-recoverable step error; replan required".into();
                }
            } else if repeat_count >= REPEAT_REPLAN_THRESHOLD {
                run.replans_without_progress += 1;
                if run.replans_without_progress >= MAX_REPLANS_WITHOUT_PROGRESS {
                    run.state = RunState::Blocked;
                    run.terminal_reason = Some("Repeated cycle with no progress".into());
                    action = "block".into();
                    reason = "Max replans without progress reached".into();
                } else {
                    run.state = RunState::Replanning;
                    action = "replan".into();
                    reason = format!("Repeated tool fingerprint {}x; trigger replan", repeat_count);
                }
            } else {
                let next = refresh_plan_readiness(&mut run.plan);
                if !run.plan.is_empty() && run.plan.iter().all(|n| n.state == PlanNodeState::Completed) {
                    run.state = RunState::Completed;
                    action = "complete".into();
                    reason = "All plan nodes completed".into();
                } else {
                    run.state = RunState::Executing;
                    let _ = next;
                }
            }

            let next_node_id = refresh_plan_readiness(&mut run.plan);
            sync_task_markdown(run);

            let decision = KernelDecision {
                action,
                state: run.state.clone(),
                next_node_id,
                retry_delay_ms,
                reason,
                run: run.clone(),
            };
            serde_json::to_value(decision).map_err(|e| e.to_string())
        }

        KernelCommand::Cancel { run_id, reason } => {
            let mut guard = store().write().map_err(|e| e.to_string())?;
            let run = guard
                .runs
                .get_mut(&run_id)
                .ok_or_else(|| format!("Run not found: {}", run_id))?;
            run.state = RunState::Cancelled;
            run.terminal_reason = Some(reason.unwrap_or_else(|| "Cancelled by user".into()));
            run.updated_at_ms = now_ms();
            for node in &mut run.plan {
                if !matches!(node.state, PlanNodeState::Completed | PlanNodeState::Failed) {
                    node.state = PlanNodeState::Cancelled;
                }
            }
            sync_task_markdown(run);
            serde_json::to_value(run.clone()).map_err(|e| e.to_string())
        }
    }
}
