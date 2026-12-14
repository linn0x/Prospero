use std::collections::HashSet;

use serde_json::Value;

use crate::agent::{Agents, CreateAgentSession};
use crate::database::validate_id;
use crate::error::{Error, Result};
use crate::protocol::{AgentKind, TerminalApprovalPolicy};
use crate::swarm::store::render_blackboard_yaml;
use crate::swarm::types::*;
use crate::worker::Database;

/// Parse the first JSON object from raw text, fenced code blocks, or inline braces.
pub fn extract_json_object(text: &str) -> Option<Value> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return None;
    }

    let mut candidates = Vec::new();
    candidates.push(trimmed.to_owned());
    let mut rest = trimmed;
    while let Some(open_idx) = rest.find("```") {
        let after_ticks = &rest[open_idx + 3..];
        let after_lang = if let Some(nl) = after_ticks.find('\n') {
            &after_ticks[nl + 1..]
        } else {
            break;
        };
        if let Some(close_idx) = after_lang.find("```") {
            let block = after_lang[..close_idx].trim();
            if !block.is_empty() {
                candidates.push(block.to_owned());
            }
            rest = &after_lang[close_idx + 3..];
        } else {
            break;
        }
    }

    let mut seen = HashSet::new();
    for candidate in candidates {
        if !seen.insert(candidate.clone()) {
            continue;
        }
        if let Ok(Value::Object(map)) = serde_json::from_str::<Value>(&candidate) {
            return Some(Value::Object(map));
        }
        for (idx, ch) in candidate.char_indices() {
            if ch != '{' {
                continue;
            }
            let slice = &candidate[idx..];
            let mut stream = serde_json::Deserializer::from_str(slice).into_iter::<Value>();
            if let Some(Ok(Value::Object(map))) = stream.next() {
                return Some(Value::Object(map));
            }
        }
    }
    None
}

pub fn bootstrap_prompt(origin: &str, goal: &str, hints: &[SwarmHint]) -> String {
    let hints_block = if hints.is_empty() {
        "(none)".to_owned()
    } else {
        hints
            .iter()
            .map(|h| format!("- [{}] ({}): {}", h.id, h.creator, h.content))
            .collect::<Vec<_>>()
            .join("\n")
    };
    format!(
        "# Task\n\
         You are executing the Bootstrap phase of a Cairn-style state-space search.\n\
         Read Origin, Goal, and Hints carefully and attempt to advance toward or solve Goal directly.\n\n\
         # Output Requirements\n\
         When you finish (or if you later receive a conclude-phase override), return ONLY one raw JSON object:\n\
         - If Goal is definitively achieved:\n\
           ```json\n{{\"accepted\": true, \"data\": {{\"fact\": {{\"description\": \"...\"}}, \"complete\": {{\"description\": \"...\"}}}}}}\n```\n\
         - Otherwise (confirmed partial findings to seed the graph):\n\
           ```json\n{{\"accepted\": true, \"data\": {{\"fact\": {{\"description\": \"...\"}}}}}}\n```\n\n\
         # Context\n\
         ## Origin\n```\n{origin}\n```\n\n\
         ## Goal\n```\n{goal}\n```\n\n\
         ## Hints\n```\n{hints_block}\n```"
    )
}

pub fn bootstrap_conclude_prompt(origin: &str, goal: &str, hints: &[SwarmHint]) -> String {
    let base = bootstrap_prompt(origin, goal, hints);
    format!(
        "# CONCLUDE PHASE OVERRIDE\n\
         Stop exploring immediately. Do NOT run any more commands or tool calls.\n\
         Summarize ONLY objective facts already confirmed so far in `data.fact.description` and return the JSON right away.\n\n\
         {base}"
    )
}

pub fn reason_prompt(board: &SwarmBlackboard) -> String {
    let graph_yaml = render_blackboard_yaml(board);
    let fact_ids = board
        .facts
        .iter()
        .filter(|f| f.id != "goal")
        .map(|f| f.id.as_str())
        .collect::<Vec<_>>()
        .join(", ");
    let open_intents = board
        .intents
        .iter()
        .filter(|i| {
            matches!(
                i.status,
                SwarmIntentStatus::Open | SwarmIntentStatus::Running
            )
        })
        .map(|i| format!("- {} ({}): {}", i.id, i.status.as_str(), i.description))
        .collect::<Vec<_>>();
    let open_block = if open_intents.is_empty() {
        "(none)".to_owned()
    } else {
        open_intents.join("\n")
    };
    let max_intents = board.config.max_intents_per_reason;
    format!(
        "# Task\n\
         You are the Reason step of a Blackboard state-space search engine.\n\
         Interpret the Fact-Intent-Hint graph below and judge two things:\n\
         1. Whether confirmed Facts already satisfy Goal.\n\
         2. If not, what non-overlapping parallel Intents (at most {max_intents}) should be explored next.\n\n\
         # Output Requirements\n\
         Return ONLY one raw JSON object:\n\
         - If Goal is already satisfied:\n\
           ```json\n{{\"accepted\": true, \"data\": {{\"complete\": {{\"from\": [\"f001\"], \"description\": \"...\"}}}}}}\n```\n\
         - If Goal is not satisfied and new Intents should be proposed:\n\
           ```json\n{{\"accepted\": true, \"data\": {{\"intents\": [{{\"from\": [\"f001\"], \"description\": \"...\"}}]}}}}\n```\n\
         - If Open/Running Intents already cover all valuable leads:\n\
           ```json\n{{\"accepted\": true, \"data\": {{}}}}\n```\n\n\
         # Context\n\
         ## Graph (YAML)\n```yaml\n{graph_yaml}\n```\n\n\
         ## Valid Fact IDs\n```\n{fact_ids}\n```\n\n\
         ## Open or Running Intents\n```\n{open_block}\n```"
    )
}

pub fn explore_prompt(board: &SwarmBlackboard, intent: &SwarmIntent) -> String {
    let graph_yaml = render_blackboard_yaml(board);
    format!(
        "# Task\n\
         You are executing an Explore worker task in a Blackboard state-space search.\n\
         Explore ONLY the assigned `Current Intent` using tools/files as needed and verify concrete findings.\n\n\
         # Output Requirements\n\
         Return ONLY one raw JSON object summarizing concise, objective new facts discovered (do not repeat old graph facts):\n\
         ```json\n{{\"accepted\": true, \"data\": {{\"description\": \"...\"}}}}\n```\n\n\
         # Context\n\
         ## Graph (YAML)\n```yaml\n{graph_yaml}\n```\n\n\
         ## Current Intent\n`{}` (from: {})\n```\n{}\n```",
        intent.id,
        intent.from.join(", "),
        intent.description
    )
}

pub fn explore_conclude_prompt(board: &SwarmBlackboard, intent: &SwarmIntent) -> String {
    format!(
        "# CONCLUDE PHASE OVERRIDE\n\
         Stop exploring immediately. Do NOT run any more commands or tool calls.\n\
         Summarize ONLY objective facts already confirmed for `{}` in `data.description` and return JSON right away.\n\n\
         {}",
        intent.id,
        explore_prompt(board, intent)
    )
}

fn parse_optional_string(val: Option<&Value>) -> Option<String> {
    val.and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned)
}

pub fn interpret_explore_output(
    intent: &SwarmIntent,
    raw_output: Option<&str>,
    status: Option<&str>,
) -> ExploreOutcome {
    let text = raw_output.unwrap_or("").trim();
    if let Some(json) = extract_json_object(text) {
        if json.get("accepted").and_then(Value::as_bool) == Some(false) {
            let reason = parse_optional_string(json.get("reason"))
                .unwrap_or_else(|| "task rejected".to_owned());
            return ExploreOutcome::Failed(reason);
        }
        let data = json.get("data").unwrap_or(&json);
        if intent.kind == SwarmIntentKind::Bootstrap
            && let Some(complete) = data.get("complete").filter(|v| v.is_object())
            && let Some(complete_desc) = parse_optional_string(complete.get("description"))
        {
            let fact_desc = data
                .get("fact")
                .and_then(|f| parse_optional_string(f.get("description")))
                .or_else(|| parse_optional_string(data.get("description")))
                .unwrap_or_else(|| complete_desc.clone());
            return ExploreOutcome::Complete {
                fact_description: fact_desc,
                complete_description: complete_desc,
            };
        }
        if let Some(fact_desc) = data
            .get("fact")
            .and_then(|f| parse_optional_string(f.get("description")))
            .or_else(|| parse_optional_string(data.get("description")))
        {
            return ExploreOutcome::Fact(fact_desc);
        }
    }
    if !text.is_empty() && status != Some("failed") {
        let fallback: String = text.chars().take(4000).collect();
        return ExploreOutcome::Fact(fallback);
    }
    ExploreOutcome::Failed("worker produced no factual output".into())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ExploreOutcome {
    Fact(String),
    Complete {
        fact_description: String,
        complete_description: String,
    },
    Failed(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProposedIntent {
    pub from: Vec<String>,
    pub description: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReasonOutcome {
    Complete {
        from: Vec<String>,
        description: String,
    },
    Propose(Vec<ProposedIntent>),
    NoOp,
    Failed(String),
}

pub fn interpret_reason_output(
    raw_output: Option<&str>,
    status: Option<&str>,
    max_intents: usize,
) -> ReasonOutcome {
    let text = raw_output.unwrap_or("").trim();
    if let Some(json) = extract_json_object(text) {
        if json.get("accepted").and_then(Value::as_bool) == Some(false) {
            let reason = parse_optional_string(json.get("reason"))
                .unwrap_or_else(|| "reason rejected".to_owned());
            return ReasonOutcome::Failed(reason);
        }
        let data = json.get("data").unwrap_or(&json);
        if let Some(complete) = data.get("complete").filter(|v| v.is_object())
            && let Some(desc) = parse_optional_string(complete.get("description"))
        {
            let from = complete
                .get("from")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(Value::as_str)
                        .map(|s| s.trim().to_owned())
                        .filter(|s| !s.is_empty())
                        .collect::<Vec<_>>()
                })
                .filter(|v| !v.is_empty())
                .unwrap_or_else(|| vec!["f001".to_owned()]);
            return ReasonOutcome::Complete {
                from,
                description: desc,
            };
        }
        if let Some(intents) = data.get("intents").and_then(Value::as_array) {
            let mut out = Vec::new();
            for item in intents.iter().take(max_intents.clamp(1, 8)) {
                let Some(desc) = parse_optional_string(item.get("description")) else {
                    continue;
                };
                let from = item
                    .get("from")
                    .and_then(Value::as_array)
                    .map(|arr| {
                        arr.iter()
                            .filter_map(Value::as_str)
                            .map(|s| s.trim().to_owned())
                            .filter(|s| !s.is_empty())
                            .collect::<Vec<_>>()
                    })
                    .filter(|v| !v.is_empty())
                    .unwrap_or_else(|| vec!["f001".to_owned()]);
                out.push(ProposedIntent {
                    from,
                    description: desc,
                });
            }
            return if out.is_empty() {
                ReasonOutcome::NoOp
            } else {
                ReasonOutcome::Propose(out)
            };
        }
        return ReasonOutcome::NoOp;
    }
    if status == Some("failed") || text.is_empty() {
        ReasonOutcome::Failed("reason turn produced no valid JSON".into())
    } else {
        ReasonOutcome::NoOp
    }
}

pub fn parse_agent_or_default(raw: Option<&str>, fallback: AgentKind) -> AgentKind {
    match raw.map(str::trim).filter(|s| !s.is_empty()) {
        Some("claude") => AgentKind::Claude,
        Some("codex") => AgentKind::Codex,
        Some("opencode") => AgentKind::Opencode,
        Some("pi") => AgentKind::Pi,
        Some("agy") => AgentKind::Agy,
        Some("deepseek") => AgentKind::Deepseek,
        _ => fallback,
    }
}

fn is_session_terminal_status(status: Option<&str>) -> bool {
    matches!(status, Some("idle" | "completed" | "failed"))
}

pub async fn reap_and_advance_blackboard(
    database: &Database,
    agents: &Agents,
    swarm_id: &str,
    workspace: &str,
    force_reason: bool,
) -> Result<bool> {
    validate_id(swarm_id)?;
    let mut changed = false;
    let board = database
        .read("swarm.bb.read", {
            let sid = swarm_id.to_owned();
            move |store| store.get_blackboard(&sid)
        })
        .await?;

    // 1. Reap completed/failed running intents
    for intent in board
        .intents
        .iter()
        .filter(|i| i.status == SwarmIntentStatus::Running)
    {
        let Some(session_id) = intent.session_id.as_ref() else {
            continue;
        };
        let (status, _last_error) = database
            .read("swarm.bb.session_status", {
                let sess = session_id.clone();
                move |store| store.session_status_and_error(&sess)
            })
            .await
            .unwrap_or((None, None));
        if !is_session_terminal_status(status.as_deref()) {
            continue;
        }
        let assistant_msg = database
            .read("swarm.bb.session_msg", {
                let sess = session_id.clone();
                move |store| store.latest_assistant_message(&sess)
            })
            .await
            .ok()
            .flatten();
        match interpret_explore_output(intent, assistant_msg.as_deref(), status.as_deref()) {
            ExploreOutcome::Complete {
                fact_description: _,
                complete_description,
            } => {
                let swm_id = swarm_id.to_owned();
                let from = intent.from.clone();
                let iid = intent.id.clone();
                let creator = intent
                    .worker_name
                    .clone()
                    .unwrap_or_else(|| "bootstrap".to_owned());
                let desc = complete_description.clone();
                let _ = database
                    .call_control("swarm.bb.complete", move |store| {
                        store.complete_blackboard(&swm_id, &from, &desc, &creator, Some(&iid))
                    })
                    .await?;
                let swm_id = swarm_id.to_owned();
                let msg = format!(
                    "[complete] Goal achieved via {}: {}",
                    intent.id, complete_description
                );
                let _ = database
                    .call_control("swarm.bb.post", move |store| {
                        store.insert_swarm_post(
                            &swm_id,
                            "main",
                            "system",
                            SwarmPostKind::Done,
                            &msg,
                        )
                    })
                    .await;
                let _ = agents.close(session_id).await;
                changed = true;
                return Ok(changed);
            }
            ExploreOutcome::Fact(desc) => {
                let swm_id = swarm_id.to_owned();
                let iid = intent.id.clone();
                let creator = intent
                    .worker_name
                    .clone()
                    .unwrap_or_else(|| "worker".to_owned());
                let (fact, _) = database
                    .call_control("swarm.bb.conclude", move |store| {
                        store.conclude_blackboard_intent(&swm_id, &iid, &desc, &creator)
                    })
                    .await?;
                if let Some(fact) = fact {
                    let swm_id = swarm_id.to_owned();
                    let msg = format!("[fact] {} ({}): {}", fact.id, intent.id, fact.description);
                    let _ = database
                        .call_control("swarm.bb.post", move |store| {
                            store.insert_swarm_post(
                                &swm_id,
                                "main",
                                "system",
                                SwarmPostKind::Status,
                                &msg,
                            )
                        })
                        .await;
                }
                let _ = agents.close(session_id).await;
                changed = true;
            }
            ExploreOutcome::Failed(reason) => {
                let swm_id = swarm_id.to_owned();
                let iid = intent.id.clone();
                let _ = database
                    .call_control("swarm.bb.fail", move |store| {
                        store.fail_blackboard_intent(&swm_id, &iid)
                    })
                    .await;
                let swm_id = swarm_id.to_owned();
                let msg = format!("[intent-failed] {}: {}", intent.id, reason);
                let _ = database
                    .call_control("swarm.bb.post", move |store| {
                        store.insert_swarm_post(
                            &swm_id,
                            "main",
                            "system",
                            SwarmPostKind::System,
                            &msg,
                        )
                    })
                    .await;
                let _ = agents.close(session_id).await;
                changed = true;
            }
        }
    }

    // 2. Reap active reason run if finished
    let mut board = database
        .read("swarm.bb.read2", {
            let sid = swarm_id.to_owned();
            move |store| store.get_blackboard(&sid)
        })
        .await?;

    if let Some(reason_run) = board.active_reason.clone()
        && let Some(session_id) = reason_run.session_id.as_ref()
    {
        let (status, _) = database
            .read("swarm.bb.reason_status", {
                let sess = session_id.clone();
                move |store| store.session_status_and_error(&sess)
            })
            .await
            .unwrap_or((None, None));
        if is_session_terminal_status(status.as_deref()) {
            let assistant_msg = database
                .read("swarm.bb.reason_msg", {
                    let sess = session_id.clone();
                    move |store| store.latest_assistant_message(&sess)
                })
                .await
                .ok()
                .flatten();
            let valid_facts: HashSet<String> = board.facts.iter().map(|f| f.id.clone()).collect();
            match interpret_reason_output(
                assistant_msg.as_deref(),
                status.as_deref(),
                board.config.max_intents_per_reason,
            ) {
                ReasonOutcome::Complete { from, description } => {
                    let swm_id = swarm_id.to_owned();
                    let rid = reason_run.id.clone();
                    let desc = description.clone();
                    let _ = database
                        .call_control("swarm.bb.reason_complete", move |store| {
                            store.complete_blackboard(&swm_id, &from, &desc, "reason", None)?;
                            store.finish_reason_run(
                                &swm_id,
                                &rid,
                                SwarmReasonStatus::Completed,
                                Some(&desc),
                            )
                        })
                        .await;
                    let swm_id = swarm_id.to_owned();
                    let msg = format!(
                        "[complete] Reason {} confirmed Goal: {}",
                        reason_run.id, description
                    );
                    let _ = database
                        .call_control("swarm.bb.post", move |store| {
                            store.insert_swarm_post(
                                &swm_id,
                                "main",
                                "system",
                                SwarmPostKind::Done,
                                &msg,
                            )
                        })
                        .await;
                    let _ = agents.close(session_id).await;
                    return Ok(true);
                }
                ReasonOutcome::Propose(items) => {
                    let mut created_ids = Vec::new();
                    for item in items {
                        let filtered_from: Vec<String> = item
                            .from
                            .into_iter()
                            .filter(|fid| valid_facts.contains(fid))
                            .collect();
                        let from = if filtered_from.is_empty() {
                            vec!["f001".to_owned()]
                        } else {
                            filtered_from
                        };
                        let swm_id = swarm_id.to_owned();
                        let desc = item.description;
                        if let Ok((intent, _)) = database
                            .call_control("swarm.bb.add_intent", move |store| {
                                store.create_blackboard_intent(
                                    &swm_id,
                                    &from,
                                    &desc,
                                    SwarmIntentKind::Explore,
                                    "reason",
                                )
                            })
                            .await
                        {
                            created_ids.push(intent.id);
                        }
                    }
                    let summary = format!(
                        "Proposed {} intent(s): {}",
                        created_ids.len(),
                        created_ids.join(", ")
                    );
                    let swm_id = swarm_id.to_owned();
                    let rid = reason_run.id.clone();
                    let sum_clone = summary.clone();
                    let _ = database
                        .call_control("swarm.bb.reason_done", move |store| {
                            store.finish_reason_run(
                                &swm_id,
                                &rid,
                                SwarmReasonStatus::Completed,
                                Some(&sum_clone),
                            )
                        })
                        .await;
                    if !created_ids.is_empty() {
                        let swm_id = swarm_id.to_owned();
                        let msg = format!("[reason] {}: {}", reason_run.id, summary);
                        let _ = database
                            .call_control("swarm.bb.post", move |store| {
                                store.insert_swarm_post(
                                    &swm_id,
                                    "main",
                                    "system",
                                    SwarmPostKind::Status,
                                    &msg,
                                )
                            })
                            .await;
                    }
                }
                ReasonOutcome::NoOp => {
                    let swm_id = swarm_id.to_owned();
                    let rid = reason_run.id.clone();
                    let _ = database
                        .call_control("swarm.bb.reason_noop", move |store| {
                            store.finish_reason_run(
                                &swm_id,
                                &rid,
                                SwarmReasonStatus::Completed,
                                Some("No additional intents needed"),
                            )
                        })
                        .await;
                }
                ReasonOutcome::Failed(err) => {
                    let swm_id = swarm_id.to_owned();
                    let rid = reason_run.id.clone();
                    let _ = database
                        .call_control("swarm.bb.reason_fail", move |store| {
                            store.finish_reason_run(
                                &swm_id,
                                &rid,
                                SwarmReasonStatus::Failed,
                                Some(&err),
                            )
                        })
                        .await;
                }
            }
            let _ = agents.close(session_id).await;
            changed = true;
            board = database
                .read("swarm.bb.read3", {
                    let sid = swarm_id.to_owned();
                    move |store| store.get_blackboard(&sid)
                })
                .await?;
        }
    }

    // Re-check status after reaping
    let summary = database
        .read("swarm.bb.summary", {
            let sid = swarm_id.to_owned();
            move |store| store.get_swarm(&sid, None)
        })
        .await?;
    if summary.swarm.status != SwarmStatus::Active || board.config.paused {
        return Ok(changed);
    }

    // 3. Claim & dispatch open intents up to max_concurrency
    let running_count = board
        .intents
        .iter()
        .filter(|i| i.status == SwarmIntentStatus::Running)
        .count();
    let slots = board.config.max_concurrency.saturating_sub(running_count);
    let open_candidates: Vec<SwarmIntent> = board
        .intents
        .iter()
        .filter(|i| i.status == SwarmIntentStatus::Open)
        .cloned()
        .collect();

    for intent in open_candidates.into_iter().take(slots) {
        let explore_agent = parse_agent_or_default(
            board
                .config
                .explore_agent
                .as_deref()
                .or(board.config.reason_agent.as_deref()),
            AgentKind::Codex,
        );
        let account_id = board
            .config
            .explore_account_id
            .clone()
            .or_else(|| board.config.reason_account_id.clone());
        let model = board
            .config
            .explore_model
            .clone()
            .or_else(|| board.config.reason_model.clone());
        let effort = board
            .config
            .explore_effort
            .clone()
            .or_else(|| board.config.reason_effort.clone());

        let worker_label = format!("bb-{}", intent.id);
        let session = agents
            .create(CreateAgentSession {
                agent: explore_agent,
                title: format!("[Blackboard] {} · {}", swarm_id, intent.id),
                workspace: workspace.to_owned(),
                auto_approve: true,
                approval_policy: Some(TerminalApprovalPolicy::Yolo),
                mode: None,
                model,
                effort,
                agent_preset: None,
                account_id,
                resume: None,
            })
            .await?;

        let claimed = database
            .call_control("swarm.bb.claim", {
                let swm_id = swarm_id.to_owned();
                let iid = intent.id.clone();
                let wname = worker_label.clone();
                let sid = session.id.clone();
                move |store| store.claim_blackboard_intent(&swm_id, &iid, &wname, &sid)
            })
            .await;

        if claimed.is_err() {
            let _ = agents.close(&session.id).await;
            continue;
        }

        let prompt = if intent.kind == SwarmIntentKind::Bootstrap {
            bootstrap_prompt(&board.origin, &board.goal, &board.hints)
        } else {
            explore_prompt(&board, &intent)
        };
        if let Err(err) = agents.send(&session.id, prompt, None, Vec::new()).await {
            let swm_id = swarm_id.to_owned();
            let iid = intent.id.clone();
            let _ = database
                .call_control("swarm.bb.claim_fail", move |store| {
                    store.fail_blackboard_intent(&swm_id, &iid)
                })
                .await;
            let swm_id = swarm_id.to_owned();
            let msg = format!("[intent-failed] Failed to start {}: {}", intent.id, err);
            let _ = database
                .call_control("swarm.bb.post", move |store| {
                    store.insert_swarm_post(&swm_id, "main", "system", SwarmPostKind::System, &msg)
                })
                .await;
            let _ = agents.close(&session.id).await;
        }
        changed = true;
    }

    // 4. Trigger Reason when appropriate
    let board = database
        .read("swarm.bb.read4", {
            let sid = swarm_id.to_owned();
            move |store| store.get_blackboard(&sid)
        })
        .await?;
    let active_reason_exists = board.active_reason.is_some();
    let bootstrap_pending = board.intents.iter().any(|i| {
        i.kind == SwarmIntentKind::Bootstrap
            && matches!(
                i.status,
                SwarmIntentStatus::Open | SwarmIntentStatus::Running
            )
    });
    if active_reason_exists || (bootstrap_pending && !force_reason) {
        return Ok(changed);
    }

    let last_reason_at = board.reasons.last().map_or(0, |r| r.created_at);
    let last_reason_failed_recent = board.reasons.last().is_some_and(|r| {
        r.status == SwarmReasonStatus::Failed
            && crate::database::now() - r.finished_at.unwrap_or(r.created_at) < 15_000
    });
    let new_fact = board.facts.iter().any(|f| f.created_at > last_reason_at);
    let new_hint = board.hints.iter().any(|h| h.created_at > last_reason_at);
    let open_or_running_count = board
        .intents
        .iter()
        .filter(|i| {
            matches!(
                i.status,
                SwarmIntentStatus::Open | SwarmIntentStatus::Running
            )
        })
        .count();

    let should_reason = force_reason
        || (!last_reason_failed_recent && (new_fact || new_hint || open_or_running_count == 0));

    if should_reason {
        let reason_agent =
            parse_agent_or_default(board.config.reason_agent.as_deref(), AgentKind::Codex);
        let session = agents
            .create(CreateAgentSession {
                agent: reason_agent,
                title: format!("[Blackboard] {} · reason", swarm_id),
                workspace: workspace.to_owned(),
                auto_approve: true,
                approval_policy: Some(TerminalApprovalPolicy::Yolo),
                mode: None,
                model: board.config.reason_model.clone(),
                effort: board.config.reason_effort.clone(),
                agent_preset: None,
                account_id: board.config.reason_account_id.clone(),
                resume: None,
            })
            .await?;
        let trigger = if force_reason {
            "manual"
        } else if new_hint {
            "new_hint"
        } else if new_fact {
            "new_fact"
        } else {
            "idle_queue"
        };
        let run = database
            .call_control("swarm.bb.reason_start", {
                let swm_id = swarm_id.to_owned();
                let trig = trigger.to_owned();
                let sid = session.id.clone();
                move |store| store.start_reason_run(&swm_id, &trig, &sid)
            })
            .await;
        match run {
            Ok(reason_run) => {
                let prompt = reason_prompt(&board);
                if let Err(err) = agents.send(&session.id, prompt, None, Vec::new()).await {
                    let swm_id = swarm_id.to_owned();
                    let rid = reason_run.id;
                    let msg = err.to_string();
                    let _ = database
                        .call_control("swarm.bb.reason_start_err", move |store| {
                            store.finish_reason_run(
                                &swm_id,
                                &rid,
                                SwarmReasonStatus::Failed,
                                Some(&msg),
                            )
                        })
                        .await;
                    let _ = agents.close(&session.id).await;
                }
                changed = true;
            }
            Err(_) => {
                let _ = agents.close(&session.id).await;
            }
        }
    }

    Ok(changed)
}

pub fn format_conclude_override_message(board: &SwarmBlackboard, intent: &SwarmIntent) -> String {
    if intent.kind == SwarmIntentKind::Bootstrap {
        bootstrap_conclude_prompt(&board.origin, &board.goal, &board.hints)
    } else {
        explore_conclude_prompt(board, intent)
    }
}

pub fn ensure_blackboard_mode_allowed(summary: &SwarmSummary) -> Result<()> {
    if summary.mode != SwarmMode::Blackboard {
        return Err(Error::Invalid(
            "this action is only valid in blackboard mode".into(),
        ));
    }
    Ok(())
}
