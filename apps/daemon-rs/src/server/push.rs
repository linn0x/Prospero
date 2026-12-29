//! Registration and decisions travel on the paired, encrypted channel.
//! Only the local provider can read an APNs target or notification key.
use super::*;
use rusqlite::OptionalExtension;

const APPROVAL_LIFETIME_MS: i64 = 10 * 60 * 1000;

struct Context {
    stamp: i64,
    shell: bool,
    approval: Option<(String, String)>,
}

// An opaque tool name, partial command or redacted argument cannot support
// an informed decision. Those prompts only open the session for inspection.
fn action(tool: &str, preview: &str, bytes: i64, workspace: &str) -> Option<String> {
    if preview.is_empty() || preview.len() > 180 || preview.len() as i64 != bytes {
        return None;
    }
    let label = match tool {
        "Bash" | "bash" | "shell" | "Shell" | "exec_command" | "commandExecution" => {
            // Include the complete command, never arbitrary arguments. Codex
            // prefixes the command with the action from approval_summary.
            let cmd = if tool == "commandExecution" {
                preview.strip_prefix("运行命令:")?
            } else {
                preview
            };
            return matches!(
                cmd,
                "pwd"
                    | "ls"
                    | "ls -la"
                    | "git status"
                    | "git status --short"
                    | "git diff"
                    | "git diff --stat"
                    | "git diff --cached"
                    | "git log -1"
                    | "cargo test"
                    | "cargo check"
                    | "cargo build"
                    | "swift build"
                    | "swift test"
                    | "go test ./..."
                    | "npm test"
                    | "npm run build"
                    | "npm run test"
                    | "make test"
                    | "pytest"
                    | "python3 -m pytest"
            )
            .then(|| format!("Shell · {cmd}"));
        }
        "Read" | "read" => "Read",
        "Write" | "write" => "Write",
        "Edit" | "MultiEdit" | "edit" => "Edit",
        _ => return None,
    };
    let path = FsPath::new(preview);
    let relative = if path.is_absolute() {
        path.strip_prefix(workspace).ok()?.to_str()?
    } else {
        preview
    };
    let lower = relative.to_ascii_lowercase();
    if relative.is_empty()
        || relative.len() > 120
        || !relative
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"/._-".contains(&b))
        || relative
            .split('/')
            .any(|part| part.is_empty() || part.starts_with('.'))
        || [
            "secret",
            "password",
            "token",
            "credential",
            "private",
            "keychain",
            "api_key",
            "apikey",
        ]
        .iter()
        .any(|word| lower.contains(word))
        || !matches!(
            path.extension()?.to_str()?,
            "rs" | "swift"
                | "js"
                | "ts"
                | "tsx"
                | "jsx"
                | "py"
                | "go"
                | "cpp"
                | "c"
                | "h"
                | "md"
                | "css"
                | "html"
                | "java"
                | "kt"
        )
    {
        return None;
    }
    Some(format!("{label} · {relative}"))
}

fn context(store: &Store, sid: &str) -> Result<Context> {
    let head = store.session(sid)?;
    if head.lifecycle != SessionLifecycle::Active
        || head.is_login_session()
        || !(head.status.is_waiting_user()
            || head.status.is_terminal()
            || head.busy_since.is_some()
            || matches!(
                head.agent_state.as_deref(),
                Some("working" | "waiting" | "finished")
            ))
    {
        return Err(Error::NotFound);
    }
    let approval = if head.kind == SessionKind::Structured
        && head.status == SessionStatus::WaitingPermission
        && head
            .agent_state
            .as_deref()
            .is_none_or(|state| state == "waiting")
    {
        // The timeline id also contains a turn prefix. The driver's pending
        // reply map is keyed by the original request id in the record body.
        store.connection.query_row(
            "SELECT json_extract(r.body,'$.requestId'), json_extract(r.body,'$.tool'), r.preview, c.bytes
             FROM timeline_records r JOIN content_heads c ON c.session_id=r.session_id AND c.id=r.id
             WHERE r.session_id=?1 AND json_extract(r.body,'$.kind')='permission_request'
             AND coalesce(json_extract(r.body,'$.resolved'),0)=0 ORDER BY r.position DESC LIMIT 1",
            [sid],
            |row| {
                let id = row.get::<_, String>(0)?;
                let tool = row.get::<_, String>(1)?;
                let preview = row.get::<_, String>(2)?;
                Ok(action(&tool, &preview, row.get(3)?, &head.workspace)
                    .filter(|_| crate::database::validate_id(&id).is_ok())
                    .map(|detail| (id, detail)))
            },
        ).optional()?.flatten()
    } else {
        None
    };
    Ok(Context {
        stamp: head
            .agent_state_at
            .or(head.busy_since)
            .unwrap_or(head.created_at),
        shell: head.kind == SessionKind::Pty || head.agent == AgentKind::Shell,
        approval,
    })
}

impl Context {
    fn approval_at(&self, now: i64) -> Option<&(String, String)> {
        if self.stamp > 0 && (0..=APPROVAL_LIFETIME_MS).contains(&now.saturating_sub(self.stamp)) {
            self.approval.as_ref()
        } else {
            None
        }
    }
}

pub(super) async fn targets(
    State(api): State<Api>,
    Path(sid): Path<String>,
) -> std::result::Result<Response, ApiError> {
    let context = api.call(move |store| context(store, &sid)).await?;
    let _guard = api.remote_config.lock().await;
    let targets = pairing::push_targets(api.database.directory(), context.shell)?;
    let mut body = json!({"items":targets, "stamp":context.stamp});
    if let Some((id, detail)) = context.approval_at(crate::database::now()) {
        body["requestId"] = json!(id);
        body["detail"] = json!(detail);
    }
    Ok((
        [(axum::http::header::CACHE_CONTROL, "no-store")],
        Json(body),
    )
        .into_response())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Decision {
    sid: String,
    req_id: String,
    stamp: i64,
    reply: String,
}

impl Decision {
    fn validate(&self, context: &Context, now: i64) -> Result<bool> {
        if self.stamp != context.stamp
            || !context
                .approval_at(now)
                .is_some_and(|(id, _)| id == &self.req_id)
        {
            return Err(Error::Conflict);
        }
        match self.reply.as_str() {
            "once" => Ok(true),
            "reject" => Ok(false),
            _ => Err(Error::Invalid("invalid notification action".into())),
        }
    }
}

async fn perform(api: &Api, device: &DeviceRecord, mut message: JsonValue) -> Result<()> {
    let fields = message.as_object_mut().ok_or(Error::Conflict)?;
    fields.remove("requestId");
    match fields
        .remove("type")
        .and_then(|v| v.as_str().map(str::to_owned))
        .as_deref()
    {
        Some("push.register") => {
            let target = if message == json!({"disabled":true}) {
                None
            } else {
                Some(serde_json::from_value::<pairing::PushTarget>(message)?)
            };
            let _guard = api.remote_config.lock().await;
            pairing::register_push(api.database.directory(), device, target)
        }
        Some("push.respond") => {
            let decision: Decision = serde_json::from_value(message)?;
            crate::database::validate_id(&decision.sid)?;
            crate::database::validate_id(&decision.req_id)?;
            let sid = decision.sid.clone();
            let context = api.call(move |store| context(store, &sid)).await?;
            {
                let _guard = api.remote_config.lock().await;
                if !pairing::can_answer_push(api.database.directory(), device, context.shell)? {
                    return Err(Error::Forbidden);
                }
            }
            let allow = decision.validate(&context, crate::database::now())?;
            // The regular live-agent path consumes an outstanding reply once.
            api.agents
                .respond_permission(&decision.sid, &decision.req_id, allow)
                .await
        }
        _ => Err(Error::Conflict),
    }
}

pub(super) async fn remote(api: &Api, device: &DeviceRecord, message: JsonValue) -> JsonValue {
    let id = message["requestId"]
        .as_str()
        .filter(|id| crate::database::validate_text(id, 100, false).is_ok())
        .unwrap_or_default()
        .to_owned();
    let ok = !id.is_empty() && perform(api, device, message).await.is_ok();
    // Never reflect a validation error containing untrusted registration data.
    json!({"type":"push.result", "requestId":id, "ok":ok})
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::{Body, to_bytes};
    use axum::http::Request;
    use tower::ServiceExt;

    #[test]
    fn decisions_require_the_current_request_and_fresh_turn() {
        let context = Context {
            stamp: 20_000,
            shell: false,
            approval: Some(("grant-1".into(), "Shell · git status".into())),
        };
        let mut decision = Decision {
            sid: "s".into(),
            req_id: "grant-1".into(),
            stamp: context.stamp,
            reply: "once".into(),
        };
        assert!(decision.validate(&context, 20_001).unwrap());
        decision.reply = "reject".into();
        assert!(!decision.validate(&context, 20_001).unwrap());
        assert!(decision.validate(&context, 19_999).is_err());
        assert!(
            decision
                .validate(&context, context.stamp + APPROVAL_LIFETIME_MS + 1)
                .is_err()
        );
        decision.reply = "always".into();
        assert!(decision.validate(&context, 20_001).is_err());
        decision.reply = "once".into();
        decision.stamp -= 1;
        assert!(decision.validate(&context, 20_001).is_err());
        decision.stamp = context.stamp;
        decision.req_id = "grant-2".into();
        assert!(decision.validate(&context, 20_001).is_err());
        let detail = |tool, text: &str| action(tool, text, text.len() as i64, "/workspace");
        assert_eq!(
            detail("commandExecution", "运行命令:git status").as_deref(),
            Some("Shell · git status")
        );
        assert_eq!(
            detail("Edit", "/workspace/src/lib.rs").as_deref(),
            Some("Edit · src/lib.rs")
        );
        assert!(detail("unknown", "ls").is_none());
        assert!(detail("Bash", "ls; echo sensitive-argument").is_none());
        assert!(detail("Edit", "/workspace/secret.rs").is_none());
        assert!(detail("Read", "../other.py").is_none());
        assert!(detail("Read", "/elsewhere/file.swift").is_none());
        assert!(action("Bash", "ls", 20, "").is_none());
        let unknown = Context {
            approval: None,
            ..context
        };
        decision.req_id = "grant-1".into();
        assert!(decision.validate(&unknown, 20_001).is_err());
    }

    #[tokio::test]
    async fn only_the_local_provider_reads_targets_and_only_for_live_sessions() {
        let directory = tempfile::tempdir().unwrap();
        let home = directory.path();
        let database = Database::open(home.to_owned()).await.unwrap();
        let token = Token::generate();
        let api = Api::new(database.clone(), token.clone());
        let phone = pairing::mint_device(home, "phone".into(), true, false).unwrap();
        let device = pairing::authenticate(home, &phone.token, &BASE64_STANDARD.encode([1; 32]))
            .unwrap()
            .unwrap();
        let registration = json!({
            "type":"push.register", "requestId":"enrol", "token":"cc".repeat(32),
            "key":BASE64_STANDARD.encode([2; 32]), "keyId":uuid::Uuid::new_v4().to_string(), "sandbox":true
        });
        let mut bad = registration.clone();
        bad["key"] = json!("malformed-private-key");
        assert_eq!(
            remote(&api, &device, bad).await,
            json!({"type":"push.result","requestId":"enrol","ok":false})
        );
        assert_eq!(
            remote(&api, &device, registration.clone()).await,
            json!({"type":"push.result","requestId":"enrol","ok":true})
        );
        let listed = serde_json::to_string(&device_view(&device)).unwrap();
        assert!(!listed.contains(registration["key"].as_str().unwrap()));
        assert!(!listed.contains(registration["token"].as_str().unwrap()));

        let head = api
            .call(|store| {
                let head = store.create_session(CreateSession {
                    agent: AgentKind::Codex,
                    kind: SessionKind::Structured,
                    title: "Test".into(),
                    workspace: "/synthetic".into(),
                })?;
                assert!(context(store, &head.id).is_err());
                store.write_timeline(
                    &head.id,
                    TimelineWrite {
                        id: "turn1-perm-grant".into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body: TimelineBody::PermissionRequest {
                            request_id: "grant".into(),
                            tool: "Bash".into(),
                            resolved: false,
                            allowed: None,
                            subagent: None,
                        },
                        text: "git status".into(),
                        replace: false,
                        subagent_id: None,
                    },
                )?;
                let revision = store.session(&head.id)?.revision;
                store.update_session(
                    &head.id,
                    UpdateSession {
                        revision,
                        title: None,
                        lifecycle: None,
                        status: Some(SessionStatus::WaitingPermission),
                    },
                )
            })
            .await
            .unwrap();
        let path = format!("/v1/push/targets/{}", head.id);
        let anonymous = || Request::builder().uri(&path).body(Body::empty()).unwrap();
        assert_eq!(
            api.router().oneshot(anonymous()).await.unwrap().status(),
            StatusCode::UNAUTHORIZED
        );
        assert_eq!(
            api.remote_router()
                .oneshot(anonymous())
                .await
                .unwrap()
                .status(),
            StatusCode::NOT_FOUND
        );
        let response = api
            .router()
            .oneshot(
                Request::builder()
                    .uri(path)
                    .header("authorization", format!("Bearer {}", token.value()))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(response.headers()["cache-control"], "no-store");
        let data = to_bytes(response.into_body(), 4096).await.unwrap();
        let body: JsonValue = serde_json::from_slice(&data).unwrap();
        assert_eq!(body["items"][0]["key"], registration["key"]);
        assert_eq!(body["items"][0]["keyId"], registration["keyId"]);
        assert_eq!(body["stamp"], json!(head.agent_state_at));
        assert_eq!(body["requestId"], "grant");
        assert_eq!(body["detail"], "Shell · git status");
        assert_eq!(body["items"].as_array().unwrap().len(), 1);
        let sid = head.id;
        api.call(move |store| {
            store.resolve_agent_permission(&sid, "turn1-perm-grant", false)?;
            assert!(context(store, &sid)?.approval.is_none());
            store.write_timeline(
                &sid,
                TimelineWrite {
                    id: "turn2-perm-sensitive".into(),
                    turn_id: "turn2".into(),
                    expected_revision: 0,
                    body: TimelineBody::PermissionRequest {
                        request_id: "sensitive".into(),
                        tool: "Bash".into(),
                        resolved: false,
                        allowed: None,
                        subagent: None,
                    },
                    text: "echo sensitive-argument".into(),
                    replace: false,
                    subagent_id: None,
                },
            )?;
            assert!(context(store, &sid)?.approval.is_none());
            let revision = store.session(&sid)?.revision;
            store.update_session(
                &sid,
                UpdateSession {
                    revision,
                    title: None,
                    lifecycle: Some(SessionLifecycle::Archived),
                    status: None,
                },
            )?;
            assert!(context(store, &sid).is_err());
            Ok(())
        })
        .await
        .unwrap();
        let disabled = json!({"type":"push.register", "requestId":"stop", "disabled":true});
        assert_eq!(remote(&api, &device, disabled).await["ok"], true);
        assert!(pairing::push_targets(home, false).unwrap().is_empty());
        database.shutdown().await.unwrap();
    }
}
