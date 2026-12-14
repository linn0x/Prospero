use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use reqwest::{Client, Method};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use crate::error::{Error, Result};

#[derive(Debug, Clone)]
pub struct ControlClient {
    base_url: String,
    token: String,
    timeout: Duration,
}

#[derive(Debug, Clone)]
pub struct ControlEnvironment {
    pub home: PathBuf,
    pub base_url: String,
    pub token_path: PathBuf,
    pub socket_path: String,
    pub cli_dir: Option<PathBuf>,
}

impl ControlEnvironment {
    pub fn vars(&self, session_id: Option<&str>) -> Vec<(String, String)> {
        let mut out = vec![
            (
                "PROSPERO_HOME".into(),
                self.home.to_string_lossy().into_owned(),
            ),
            ("PROSPERO_CONTROL_HTTP".into(), self.base_url.clone()),
            // A detached shell retains its environment across daemon restarts.
            // Commands discover the current port/token on each invocation.
            ("PROSPERO_CONTROL_DISCOVERY".into(), "home".into()),
            (
                "PROSPERO_CONTROL_TOKEN_PATH".into(),
                self.token_path.to_string_lossy().into_owned(),
            ),
            (
                "PROSPERO_CONTROL_SOCKET_PATH".into(),
                self.socket_path.clone(),
            ),
            ("PROSPERO_CONTROL_SOCK".into(), self.socket_path.clone()),
        ];
        if let Some(session_id) = session_id {
            out.push(("PROSPERO_SESSION_ID".into(), session_id.to_owned()));
        }
        if let Some(path) = self.path() {
            out.push(("PATH".into(), path));
        }
        out
    }

    fn path(&self) -> Option<String> {
        let cli_dir = self.cli_dir.as_ref()?;
        let mut entries = vec![cli_dir.clone()];
        if let Some(path) = std::env::var_os("PATH") {
            entries.extend(std::env::split_paths(&path));
        }
        std::env::join_paths(entries)
            .ok()
            .map(|value| value.to_string_lossy().into_owned())
    }
}

#[derive(Debug, Clone, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct ConnectionFile {
    api_version: u32,
    base_url: String,
    token: String,
}

impl ControlClient {
    pub fn from_home(home: &Path) -> Result<Self> {
        Self::from_home_with_overrides(home, None, None)
    }

    pub fn from_home_with_overrides(
        home: &Path,
        base_url: Option<String>,
        token_path: Option<&Path>,
    ) -> Result<Self> {
        let mut connection = match base_url {
            Some(base_url) => ConnectionFile {
                api_version: crate::protocol::API_VERSION,
                base_url,
                token: String::new(),
            },
            None => read_connection(home)?,
        };
        if let Some(token_path) = token_path {
            connection.token = read_token(token_path)?;
        }
        if !valid_base_url(&connection.base_url) || !valid_token(&connection.token) {
            return Err(Error::Invalid("invalid daemon connection file".into()));
        }
        Ok(Self {
            base_url: connection.base_url.trim_end_matches('/').to_owned(),
            token: connection.token,
            timeout: Duration::from_secs(30),
        })
    }

    pub fn from_env_or_home(home: &Path) -> Result<Self> {
        if std::env::var("PROSPERO_CONTROL_DISCOVERY").as_deref() == Ok("home") {
            return Self::from_home(home);
        }
        if let Some(base_url) = std::env::var("PROSPERO_CONTROL_HTTP")
            .ok()
            .filter(|value| !value.trim().is_empty())
        {
            let token_path = std::env::var_os("PROSPERO_CONTROL_TOKEN_PATH")
                .map(PathBuf::from)
                .unwrap_or_else(|| home.join("control.token"));
            return Self::from_home_with_overrides(home, Some(base_url), Some(&token_path));
        }
        Self::from_home(home)
    }

    pub fn with_timeout(mut self, timeout: Duration) -> Self {
        self.timeout = timeout;
        self
    }

    pub async fn get<T: DeserializeOwned>(&self, path: &str) -> Result<T> {
        self.request(Method::GET, path, None).await
    }

    pub async fn post<T: DeserializeOwned>(&self, path: &str, body: Value) -> Result<T> {
        self.request(Method::POST, path, Some(body)).await
    }

    pub async fn patch<T: DeserializeOwned>(&self, path: &str, body: Value) -> Result<T> {
        self.request(Method::PATCH, path, Some(body)).await
    }

    pub async fn delete<T: DeserializeOwned>(&self, path: &str, body: Option<Value>) -> Result<T> {
        self.request(Method::DELETE, path, body).await
    }

    async fn request<T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<Value>,
    ) -> Result<T> {
        let url = format!("{}{}", self.base_url, path);
        let mut request = Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .timeout(self.timeout)
            .build()
            .map_err(|error| Error::Invalid(error.to_string()))?
            .request(method, url)
            .bearer_auth(&self.token);
        if let Ok(session_id) = std::env::var("PROSPERO_SESSION_ID") {
            let trimmed = session_id.trim();
            if !trimmed.is_empty() {
                request = request.header("x-prospero-session-id", trimmed);
            }
        }
        if let Some(body) = body {
            request = request.json(&body);
        }
        let response = request
            .send()
            .await
            .map_err(|error| Error::Invalid(format!("无法连接本机 Rust 服务: {error}")))?;
        let status = response.status();
        let bytes = response
            .bytes()
            .await
            .map_err(|error| Error::Invalid(format!("无法读取 Rust 服务响应: {error}")))?;
        if !status.is_success() {
            let value = serde_json::from_slice::<Value>(&bytes).unwrap_or(Value::Null);
            let message = value
                .get("message")
                .and_then(Value::as_str)
                .or_else(|| value.get("error").and_then(Value::as_str))
                .map(str::to_owned)
                .unwrap_or_else(|| String::from_utf8_lossy(&bytes).trim().to_owned());
            let code = value
                .get("code")
                .and_then(Value::as_str)
                .unwrap_or("request_failed");
            if code == "busy" && value.get("resource").and_then(Value::as_str).is_some() {
                return Err(Error::Backpressure(crate::error::ResourceBackpressure {
                    retry_after_ms: value
                        .get("retryAfterMs")
                        .and_then(Value::as_u64)
                        .unwrap_or(100),
                    operation: value
                        .get("operation")
                        .and_then(Value::as_str)
                        .unwrap_or("request")
                        .into(),
                    resource: value["resource"].as_str().unwrap().into(),
                    queue_depth: value.get("queueDepth").and_then(Value::as_u64).unwrap_or(0)
                        as usize,
                    queue_capacity: value
                        .get("queueCapacity")
                        .and_then(Value::as_u64)
                        .unwrap_or(0) as usize,
                    side_effect_committed: value
                        .get("sideEffectCommitted")
                        .and_then(Value::as_bool),
                }));
            }
            return Err(Error::Feature(
                code.into(),
                format!(
                    "Rust 服务请求失败（{}）{}",
                    status.as_u16(),
                    if message.is_empty() {
                        String::new()
                    } else {
                        format!("：{message}")
                    }
                ),
            ));
        }
        serde_json::from_slice(&bytes).map_err(Into::into)
    }
}

fn read_connection(home: &Path) -> Result<ConnectionFile> {
    let path = home.join("connection.json");
    let raw = fs::read_to_string(&path).map_err(|error| {
        Error::Invalid(format!(
            "无法读取 Rust daemon 连接文件 {}：{error}",
            path.display()
        ))
    })?;
    let connection: ConnectionFile = serde_json::from_str(&raw)?;
    if connection.api_version != crate::protocol::API_VERSION {
        return Err(Error::Invalid("invalid daemon connection file".into()));
    }
    Ok(connection)
}

fn read_token(path: &Path) -> Result<String> {
    let token = fs::read_to_string(path)
        .map_err(|error| {
            Error::Invalid(format!(
                "无法读取控制 token 文件 {}：{error}",
                path.display()
            ))
        })?
        .trim()
        .to_owned();
    if !valid_token(&token) {
        return Err(Error::Invalid("invalid daemon credential".into()));
    }
    Ok(token)
}

pub fn prospero_home(data_dir: Option<PathBuf>) -> PathBuf {
    data_dir
        .or_else(|| std::env::var_os("PROSPERO_HOME").map(PathBuf::from))
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".prospero")))
        .or_else(|| {
            std::env::var_os("USERPROFILE").map(|home| PathBuf::from(home).join(".prospero"))
        })
        .unwrap_or_else(|| PathBuf::from(".prospero"))
}

fn valid_base_url(value: &str) -> bool {
    let Ok(url) = url::Url::parse(value) else {
        return false;
    };
    url.scheme() == "http"
        && matches!(
            url.host_str(),
            Some("127.0.0.1") | Some("[::1]") | Some("::1")
        )
        && url.username().is_empty()
        && url.password().is_none()
}

fn valid_token(value: &str) -> bool {
    value.len() == 64 && value.bytes().all(|byte| byte.is_ascii_hexdigit())
}

fn ensure_action_ok(value: Value, default_code: &str, default_message: &str) -> Result<Value> {
    if value.get("ok") == Some(&Value::Bool(false)) {
        let error_obj = value.get("error");
        let message = error_obj
            .and_then(|err| {
                err.get("message")
                    .and_then(Value::as_str)
                    .or_else(|| err.as_str())
            })
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .unwrap_or(default_message);
        let code = error_obj
            .and_then(|err| err.get("code").and_then(Value::as_str))
            .or_else(|| value.get("code").and_then(Value::as_str))
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .unwrap_or(default_code);
        return Err(Error::Feature(code.to_owned(), message.to_owned()));
    }
    Ok(value)
}

fn ensure_bot_action_ok(value: Value) -> Result<Value> {
    ensure_action_ok(value, "bot_action_failed", "Bot 操作失败")
}

fn ensure_swarm_action_ok(value: Value) -> Result<Value> {
    ensure_action_ok(value, "swarm_action_failed", "Swarm 操作失败")
}

pub async fn control_method(home: &Path, method: &str, params: Value) -> Result<Value> {
    if matches!(method, "task.done" | "task.fail")
        && std::env::var_os("PROSPERO_EXECUTION_HOST_SOCKET").is_some()
    {
        return submit_host_delivery(method, &params).await;
    }
    let client = ControlClient::from_env_or_home(home)?.with_timeout(timeout_for(method, &params));
    match method {
        "operation.get" => {
            let id = required_id(&params, "operationId")?;
            let wait = params.get("wait").and_then(Value::as_bool).unwrap_or(false);
            let timeout = params.get("timeout").and_then(Value::as_u64).unwrap_or(30);
            wait_operation(&client, &id, wait, Duration::from_secs(timeout.min(86400))).await
        }
        "cross_model.child.sources" | "cross_model.child.workspaces" => {
            fetch_cross_model_child_sources(&client, home).await
        }
        "cross_model.child.list" => {
            let parent = optional_text(&params, "parentSessionId");
            let status = optional_text(&params, "status");
            let mut query = Vec::new();
            if let Some(status) = status {
                query.push(format!("status={}", query_component(&status)));
            }
            if params
                .get("pendingResult")
                .and_then(Value::as_bool)
                .unwrap_or(false)
            {
                query.push("pendingResult=true".into());
            }
            let path = if let Some(parent) = parent {
                format!(
                    "/v1/agent-sessions/{}/cross-model-children{}",
                    path_component(&parent),
                    if query.is_empty() {
                        String::new()
                    } else {
                        format!("?{}", query.join("&"))
                    },
                )
            } else {
                format!(
                    "/v1/cross-model-children{}",
                    if query.is_empty() {
                        String::new()
                    } else {
                        format!("?{}", query.join("&"))
                    },
                )
            };
            client.get(&path).await
        }
        "cross_model.child.get" => {
            let parent = required_id(&params, "parentSessionId")?;
            let child = required_id(&params, "childSessionId")?;
            client
                .get(&format!(
                    "/v1/agent-sessions/{}/cross-model-children/{}",
                    path_component(&parent),
                    path_component(&child),
                ))
                .await
        }
        "cross_model.child.logs" => {
            let parent = required_id(&params, "parentSessionId")?;
            let child = required_id(&params, "childSessionId")?;
            let limit = params
                .get("limit")
                .and_then(Value::as_i64)
                .filter(|value| (1..=100).contains(value))
                .unwrap_or(80);
            client
                .get(&format!(
                    "/v1/agent-sessions/{}/cross-model-children/{}/logs?limit={}",
                    path_component(&parent),
                    path_component(&child),
                    limit,
                ))
                .await
        }
        "cross_model.child.result" => {
            let parent = required_id(&params, "parentSessionId")?;
            let child = required_id(&params, "childSessionId")?;
            client
                .get(&format!(
                    "/v1/agent-sessions/{}/cross-model-children/{}/result",
                    path_component(&parent),
                    path_component(&child),
                ))
                .await
        }
        "cross_model.child.start" => {
            let parent = required_id(&params, "parentSessionId")?;
            let source = optional_text(&params, "sourceId").unwrap_or_default();
            let route = optional_text(&params, "routeId").unwrap_or_default();
            let revision = params.get("revision").and_then(Value::as_i64).unwrap_or(0);
            if !source.is_empty() && !matches!(source.as_str(), "subscription" | "native") {
                let _ = required_id(&params, "sourceId")?;
                let _ = required_id(&params, "routeId")?;
                if revision <= 0 {
                    return Err(Error::Invalid("模型源版本无效".into()));
                }
            }
            let agent = required_text(&params, "agent")?;
            let task = required_text(&params, "task")?;
            client
                .post(
                    &format!(
                        "/v1/agent-sessions/{}/cross-model-children",
                        path_component(&parent)
                    ),
                    strip_empty(
                        json!({
                            "sourceId": source,
                            "routeId": route,
                            "revision": revision,
                            "agent": agent,
                            "task": task,
                            "title": optional_text(&params, "title"),
                            "workspace": optional_text(&params, "workspace"),
                            "accountId": optional_text(&params, "accountId"),
                            "model": optional_text(&params, "model"),
                            "effort": optional_text(&params, "effort"),
                        }),
                        &[],
                    ),
                )
                .await
        }
        "cross_model.child.follow_up" => {
            let parent = required_id(&params, "parentSessionId")?;
            let child = required_id(&params, "childSessionId")?;
            let task = required_text(&params, "task")?;
            client
                .post(
                    &format!(
                        "/v1/agent-sessions/{}/cross-model-children/{}/follow-up",
                        path_component(&parent),
                        path_component(&child),
                    ),
                    json!({"task":task}),
                )
                .await
        }
        "cross_model.child.message" => {
            let parent = required_id(&params, "parentSessionId")?;
            let child = required_id(&params, "childSessionId")?;
            let text = required_text(&params, "text")?;
            client
                .post(
                    &format!(
                        "/v1/agent-sessions/{}/cross-model-children/{}/message",
                        path_component(&parent),
                        path_component(&child),
                    ),
                    json!({"text":text}),
                )
                .await
        }
        "cross_model.child.cancel" => {
            let parent = required_id(&params, "parentSessionId")?;
            let child = required_id(&params, "childSessionId")?;
            client
                .post(
                    &format!(
                        "/v1/agent-sessions/{}/cross-model-children/{}/cancel",
                        path_component(&parent),
                        path_component(&child),
                    ),
                    strip_empty(json!({"reason": optional_text(&params, "reason")}), &[]),
                )
                .await
        }
        "cross_model.child.redeliver" => {
            let parent = required_id(&params, "parentSessionId")?;
            let child = required_id(&params, "childSessionId")?;
            client
                .post(
                    &format!(
                        "/v1/agent-sessions/{}/cross-model-children/{}/redeliver",
                        path_component(&parent),
                        path_component(&child),
                    ),
                    json!({}),
                )
                .await
        }
        "cross_model.child.ack" => {
            let parent = required_id(&params, "parentSessionId")?;
            let child = required_id(&params, "childSessionId")?;
            client
                .post(
                    &format!(
                        "/v1/agent-sessions/{}/cross-model-children/{}/ack",
                        path_component(&parent),
                        path_component(&child),
                    ),
                    json!({}),
                )
                .await
        }
        "cross_model.child.check" => {
            let parent = required_id(&params, "parentSessionId")?;
            let delay_seconds = params
                .get("delaySeconds")
                .and_then(Value::as_i64)
                .filter(|value| (1..=7 * 24 * 60 * 60).contains(value))
                .ok_or_else(|| Error::Invalid("检查延时必须在 1 秒到 7 天之间".into()))?;
            client
                .post(
                    &format!(
                        "/v1/agent-sessions/{}/cross-model-checks",
                        path_component(&parent),
                    ),
                    json!({"delaySeconds":delay_seconds}),
                )
                .await
        }
        "plugin.list" => client.get("/v1/plugins").await,
        "plugin.service.status" => client.get("/v1/plugin-services").await,
        "plugin.service.start" => {
            let plugin_id = required_plugin_id(&params, "pluginId")?;
            let service_id = required_plugin_id(&params, "serviceId")?;
            client
                .post(
                    &format!(
                        "/v1/plugin/{}/service/{}/start",
                        path_component(&plugin_id),
                        path_component(&service_id)
                    ),
                    json!({}),
                )
                .await
        }
        "plugin.service.stop" => {
            let plugin_id = required_plugin_id(&params, "pluginId")?;
            let service_id = required_plugin_id(&params, "serviceId")?;
            client
                .post(
                    &format!(
                        "/v1/plugin/{}/service/{}/stop",
                        path_component(&plugin_id),
                        path_component(&service_id)
                    ),
                    json!({}),
                )
                .await
        }
        "plugin.service.restart" => {
            let plugin_id = required_plugin_id(&params, "pluginId")?;
            let service_id = required_plugin_id(&params, "serviceId")?;
            client
                .post(
                    &format!(
                        "/v1/plugin/{}/service/{}/restart",
                        path_component(&plugin_id),
                        path_component(&service_id)
                    ),
                    json!({}),
                )
                .await
        }
        "plugin.service.health" => {
            let plugin_id = required_plugin_id(&params, "pluginId")?;
            let service_id = required_plugin_id(&params, "serviceId")?;
            client
                .get(&format!(
                    "/v1/plugin/{}/service/{}/health",
                    path_component(&plugin_id),
                    path_component(&service_id)
                ))
                .await
        }
        "schedule.list" => client.get("/v1/schedules").await,
        "schedule.get" => {
            let id = required_schedule_id(&params)?;
            client
                .get(&format!("/v1/schedules/{}", path_component(&id)))
                .await
        }
        "schedule.create" => {
            client
                .post("/v1/schedules", strip_empty(params, &["type", "requestId"]))
                .await
        }
        "schedule.update" => {
            let id = required_schedule_id(&params)?;
            client
                .patch(
                    &format!("/v1/schedules/{}", path_component(&id)),
                    strip_empty(params, &["type", "requestId", "actorSessionId"]),
                )
                .await
        }
        "schedule.pause" => {
            let id = required_schedule_id(&params)?;
            client
                .post(
                    &format!("/v1/schedules/{}/pause", path_component(&id)),
                    json!({}),
                )
                .await
        }
        "schedule.resume" => {
            let id = required_schedule_id(&params)?;
            client
                .post(
                    &format!("/v1/schedules/{}/resume", path_component(&id)),
                    json!({}),
                )
                .await
        }
        "schedule.delete" => {
            let id = required_schedule_id(&params)?;
            client
                .delete(&format!("/v1/schedules/{}", path_component(&id)), None)
                .await
        }
        "schedule.run" => {
            let id = required_schedule_id(&params)?;
            client
                .post(
                    &format!("/v1/schedules/{}/run", path_component(&id)),
                    json!({}),
                )
                .await
        }
        "orchestration.snapshot" => {
            let (runs, tasks, dispatches, gates, worktree_assets) = tokio::try_join!(
                client.get::<Value>("/v1/runs"),
                client.get::<Value>("/v1/tasks"),
                client.get::<Value>("/v1/dispatches"),
                client.get::<Value>("/v1/gates"),
                client.get::<Value>("/v1/worktrees"),
            )?;
            let schedules = client
                .get::<Value>("/v1/schedules")
                .await
                .unwrap_or(json!([]));
            Ok(json!({
                "runs": map_by_id(runs),
                "tasks": map_by_id(tasks),
                "dispatches": map_by_id(dispatches),
                "gates": map_by_id(gates),
                "worktreeAssets": map_by_id(worktree_assets),
                "schedules": map_by_id(schedules),
            }))
        }
        "run.create" => {
            client
                .post(
                    "/v1/runs",
                    strip_empty(
                        json!({
                            "objective": required_text(&params, "objective")?,
                            "coordinatorSessionId": optional_text(&params, "coordinatorSessionId"),
                        }),
                        &[],
                    ),
                )
                .await
        }
        "run.list" => client.get("/v1/runs").await,
        "run.complete" => {
            let run_id = required_id(&params, "runId")?;
            client
                .post(
                    &format!("/v1/runs/{}/complete", path_component(&run_id)),
                    json!({"allowFailedTasks": params.get("allowFailedTasks").and_then(Value::as_bool).unwrap_or(false)}),
                )
                .await
        }
        "run.abandon" => {
            let run_id = required_id(&params, "runId")?;
            client
                .post(
                    &format!("/v1/runs/{}/abandon", path_component(&run_id)),
                    json!({}),
                )
                .await
        }
        "run.delete" => {
            let run_id = required_id(&params, "runId")?;
            client
                .delete(
                    &format!("/v1/runs/{}", path_component(&run_id)),
                    Some(json!({"force": params.get("force").and_then(Value::as_bool).unwrap_or(false)})),
                )
                .await
        }
        "task.create" => {
            client
                .post(
                    "/v1/tasks",
                    json!({
                        "runId": required_id(&params, "runId")?,
                        "title": required_text(&params, "title")?,
                        "spec": required_text(&params, "spec")?,
                        "skills": string_list(&params, "skills")?,
                        "deps": string_list(&params, "deps")?,
                        "parentId": optional_text(&params, "parentId"),
                    }),
                )
                .await
        }
        "task.list" => {
            if let Some(run_id) = optional_text(&params, "runId") {
                client
                    .get(&format!("/v1/tasks?runId={}", query_component(&run_id)))
                    .await
            } else {
                client.get("/v1/tasks").await
            }
        }
        "task.activities" => {
            let run_id = required_id(&params, "runId")?;
            client
                .post(
                    &format!("/v1/runs/{}/task-activities", path_component(&run_id)),
                    json!({"taskIds": string_list(&params, "taskIds")?}),
                )
                .await
        }
        "worker.start.get" => {
            let id = required_id(&params, "operationId")?;
            client
                .get(&format!(
                    "/v1/workers/start-operations/{}",
                    path_component(&id)
                ))
                .await
        }
        "worker.start.cancel" => {
            let id = required_id(&params, "operationId")?;
            client
                .delete(
                    &format!("/v1/workers/start-operations/{}", path_component(&id)),
                    None,
                )
                .await
        }
        "task.get" => {
            let task_id = required_id(&params, "taskId")?;
            client
                .get(&format!("/v1/tasks/{}", path_component(&task_id)))
                .await
        }
        "task.cancel" => {
            let task_id = required_id(&params, "taskId")?;
            client
                .post(
                    &format!("/v1/tasks/{}/cancel", path_component(&task_id)),
                    strip_empty(json!({"reason": optional_text(&params, "reason")}), &[]),
                )
                .await
        }
        "task.retry" => {
            let task_id = required_id(&params, "taskId")?;
            client
                .post(
                    &format!("/v1/tasks/{}/retry", path_component(&task_id)),
                    json!({}),
                )
                .await
        }
        "task.done" => {
            let task_id = required_id(&params, "taskId")?;
            client
                .post(
                    &format!("/v1/tasks/{}/complete", path_component(&task_id)),
                    strip_empty(
                        json!({"body": required_text(&params, "body")?, "actorSessionId": optional_text(&params, "actorSessionId"), "operationId": optional_text(&params, "operationId")}),
                        &[],
                    ),
                )
                .await
        }
        "task.fail" => {
            let task_id = required_id(&params, "taskId")?;
            client
                .post(
                    &format!("/v1/tasks/{}/fail", path_component(&task_id)),
                    strip_empty(
                        json!({"body": required_text(&params, "body")?, "actorSessionId": optional_text(&params, "actorSessionId"), "operationId": optional_text(&params, "operationId")}),
                        &[],
                    ),
                )
                .await
        }
        "worker.start" => client
            .post(
                if params
                    .get("queued")
                    .and_then(Value::as_bool)
                    .unwrap_or(false)
                {
                    "/v1/workers/start?queued=true"
                } else {
                    "/v1/workers/start"
                },
                strip_empty(
                    json!({
                    "taskId": required_id(&params, "taskId")?,
                    "agent": optional_text(&params, "agent").unwrap_or_else(|| "claude".into()),
                    "worktree": optional_text(&params, "worktree").unwrap_or_else(|| "none".into()),
                    "cwd": required_text(&params, "cwd")?,
                    "kind": optional_text(&params, "kind"),
                    "approvalPolicy": optional_text(&params, "approvalPolicy"),
                    "skills": string_list(&params, "skills")?,
                    "accountId": optional_text(&params, "accountId"),
                    "pluginId": optional_text(&params, "pluginId"),
                    "profileId": optional_text(&params, "profileId"),
                    "operationId": optional_text(&params, "operationId"),
                    }),
                    &[],
                ),
            )
            .await,
        "worker.stop" => {
            client
                .post(
                    "/v1/workers/stop",
                    strip_empty(
                        json!({
                        "taskId": required_id(&params, "taskId")?,
                        "operationId": optional_text(&params, "operationId"),
                        "reason": optional_text(&params, "reason"),
                        "finalStatus": optional_text(&params, "finalStatus"),
                        }),
                        &[],
                    ),
                )
                .await
        }
        "worktree.list" => {
            if let Some(run_id) = optional_text(&params, "runId") {
                client
                    .get(&format!("/v1/worktrees?runId={}", query_component(&run_id)))
                    .await
            } else {
                client.get("/v1/worktrees").await
            }
        }
        "worktree.inspect" => {
            let asset_id = required_id(&params, "assetId")?;
            client
                .post(
                    &format!("/v1/worktrees/{}/inspect", path_component(&asset_id)),
                    json!({"targetRef": optional_text(&params, "targetRef").unwrap_or_else(|| "HEAD".into())}),
                )
                .await
        }
        "worktree.cleanup" => {
            let asset_id = required_id(&params, "assetId")?;
            client
                .post(
                    &format!("/v1/worktrees/{}/cleanup", path_component(&asset_id)),
                    json!({
                        "targetRef": optional_text(&params, "targetRef").unwrap_or_else(|| "HEAD".into()),
                        "confirm": params.get("confirm").and_then(Value::as_bool).unwrap_or(false),
                        "deleteBranch": params.get("deleteBranch").and_then(Value::as_bool).unwrap_or(false),
                    }),
                )
                .await
        }
        "automation.start" => {
            let run_id = required_id(&params, "runId")?;
            client
                .post(
                    &format!("/v1/runs/{}/automation/start", path_component(&run_id)),
                    strip_empty(
                        json!({
                        "runId": run_id,
                        "agent": optional_text(&params, "agent").unwrap_or_else(|| "claude".into()),
                        "accountId": optional_text(&params, "accountId"),
                        "approvalPolicy": required_text(&params, "approvalPolicy")?,
                        "workspace": required_text(&params, "workspace")?,
                        "cwd": required_text(&params, "cwd")?,
                        }),
                        &[],
                    ),
                )
                .await
        }
        "automation.pause" => {
            let run_id = required_id(&params, "runId")?;
            client
                .post(
                    &format!("/v1/runs/{}/automation/pause", path_component(&run_id)),
                    json!({}),
                )
                .await
        }
        "gate.create" => {
            let run_id = required_id(&params, "runId")?;
            client
                .post(
                    &format!("/v1/runs/{}/gates", path_component(&run_id)),
                    strip_empty(
                        json!({
                        "taskId": optional_text(&params, "taskId"),
                        "question": required_text(&params, "question")?,
                        "options": string_list(&params, "options")?,
                        }),
                        &[],
                    ),
                )
                .await
        }
        "gate.resolve" => {
            let gate_id = required_id(&params, "gateId")?;
            client
                .post(
                    &format!("/v1/gates/{}/resolve", path_component(&gate_id)),
                    json!({"decision": required_text(&params, "decision")?}),
                )
                .await
        }
        "gate.list" => {
            let mut query = Vec::new();
            if let Some(run_id) = optional_text(&params, "runId") {
                query.push(format!("runId={}", query_component(&run_id)));
            }
            if let Some(status) = optional_text(&params, "status") {
                query.push(format!("status={}", query_component(&status)));
            }
            let suffix = if query.is_empty() {
                String::new()
            } else {
                format!("?{}", query.join("&"))
            };
            client.get(&format!("/v1/gates{suffix}")).await
        }
        "mail.send" => {
            client
                .post(
                    "/v1/messages",
                    strip_empty(
                        json!({
                        "runId": required_id(&params, "runId")?,
                        "from": required_text(&params, "from")?,
                        "to": required_text(&params, "to")?,
                        "type": required_text(&params, "type")?,
                        "subject": required_text(&params, "subject")?,
                        "body": required_text(&params, "body")?,
                        "threadId": optional_text(&params, "threadId"),
                        "taskId": optional_text(&params, "taskId"),
                        }),
                        &[],
                    ),
                )
                .await
        }
        "mail.check" => check_messages(&client, params).await,
        "mail.ask" => ask_message(&client, params).await,
        "mail.reply" => reply_message(&client, params).await,
        "bot.list" => client.get("/v1/bots").await,
        "bot.dispatch" => {
            let bot_id = required_text(&params, "botId")?;
            let task = required_text(&params, "task")?;
            let thread_id = optional_text(&params, "threadId");
            let title = optional_text(&params, "title");
            let req_id = format!("cli-{}", uuid::Uuid::new_v4().simple());
            ensure_bot_action_ok(
                client
                    .post(
                        "/v1/bots",
                        json!({
                            "type": "bot.action",
                            "requestId": req_id,
                            "action": strip_empty(
                                json!({
                                    "kind": "thread.dispatch",
                                    "botId": bot_id,
                                    "task": task,
                                    "threadId": thread_id,
                                    "title": title,
                                }),
                                &[],
                            ),
                        }),
                    )
                    .await?,
            )
        }
        "bot.task.list" => {
            let bot_id = required_text(&params, "botId")?;
            let bots: Value = client.get("/v1/bots").await?;
            let tasks = bots
                .as_array()
                .and_then(|list| {
                    list.iter()
                        .find(|b| b.get("id").and_then(Value::as_str) == Some(bot_id.as_str()))
                })
                .and_then(|b| b.get("tasks").cloned())
                .unwrap_or_else(|| json!([]));
            Ok(tasks)
        }
        "bot.task.create" => {
            let bot_id = required_text(&params, "botId")?;
            let name = required_text(&params, "name")?;
            let prompt = required_text(&params, "prompt")?;
            let kind = optional_text(&params, "kind").unwrap_or_else(|| "cron".into());
            let rrule = optional_text(&params, "rrule");
            let run_at = params.get("runAt").and_then(Value::as_i64);
            let delivery =
                optional_text(&params, "delivery").unwrap_or_else(|| "primary_thread".into());
            let notify_feishu_chat_id = optional_text(&params, "notifyFeishuChatId");
            let req_id = format!("cli-{}", uuid::Uuid::new_v4().simple());
            ensure_bot_action_ok(
                client
                    .post(
                        "/v1/bots",
                        json!({
                            "type": "bot.action",
                            "requestId": req_id,
                            "action": {
                                "kind": "task.create",
                                "botId": bot_id,
                                "input": strip_empty(
                                    json!({
                                        "name": name,
                                        "prompt": prompt,
                                        "kind": kind,
                                        "rrule": rrule,
                                        "runAt": run_at,
                                        "delivery": delivery,
                                        "notifyApp": true,
                                        "notifyFeishuChatId": notify_feishu_chat_id,
                                    }),
                                    &[],
                                ),
                            },
                        }),
                    )
                    .await?,
            )
        }
        "bot.task.pause" | "bot.task.resume" | "bot.task.delete" | "bot.task.run" => {
            let bot_id = required_text(&params, "botId")?;
            let task_id = required_text(&params, "taskId")?;
            let action_kind = match method {
                "bot.task.pause" => "task.pause",
                "bot.task.resume" => "task.resume",
                "bot.task.delete" => "task.delete",
                _ => "task.run",
            };
            let req_id = format!("cli-{}", uuid::Uuid::new_v4().simple());
            ensure_bot_action_ok(
                client
                    .post(
                        "/v1/bots",
                        json!({
                            "type": "bot.action",
                            "requestId": req_id,
                            "action": {
                                "kind": action_kind,
                                "botId": bot_id,
                                "taskId": task_id,
                            },
                        }),
                    )
                    .await?,
            )
        }
        "bot.memory.list" => {
            let bot_id = required_text(&params, "botId")?;
            let bots: Value = client.get("/v1/bots").await?;
            let items = bots
                .as_array()
                .and_then(|list| {
                    list.iter()
                        .find(|b| b.get("id").and_then(Value::as_str) == Some(bot_id.as_str()))
                })
                .and_then(|b| b.get("memoryItems").cloned())
                .unwrap_or_else(|| json!([]));
            Ok(items)
        }
        "bot.memory.add" => {
            let bot_id = required_text(&params, "botId")?;
            let category = optional_text(&params, "category").unwrap_or_else(|| "fact".into());
            let content = required_text(&params, "content")?;
            let pinned = params
                .get("pinned")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let req_id = format!("cli-{}", uuid::Uuid::new_v4().simple());
            ensure_bot_action_ok(
                client
                    .post(
                        "/v1/bots",
                        json!({
                            "type": "bot.action",
                            "requestId": req_id,
                            "action": {
                                "kind": "memory.item.add",
                                "botId": bot_id,
                                "category": category,
                                "content": content,
                                "pinned": pinned,
                                "source": "auto",
                            },
                        }),
                    )
                    .await?,
            )
        }
        "bot.memory.delete" => {
            let bot_id = required_text(&params, "botId")?;
            let item_id = required_text(&params, "itemId")?;
            let req_id = format!("cli-{}", uuid::Uuid::new_v4().simple());
            ensure_bot_action_ok(
                client
                    .post(
                        "/v1/bots",
                        json!({
                            "type": "bot.action",
                            "requestId": req_id,
                            "action": {
                                "kind": "memory.item.delete",
                                "botId": bot_id,
                                "itemId": item_id,
                            },
                        }),
                    )
                    .await?,
            )
        }
        "swarm.list" => client.get("/v1/swarms").await,
        "swarm.get" => {
            let env_swarm_id = env_non_empty("PROSPERO_SWARM_ID");
            let path = build_swarm_get_path(&params, env_swarm_id.as_deref())?;
            client.get(&path).await
        }
        "swarm.create"
        | "swarm.title"
        | "swarm.overview_set"
        | "swarm.overview"
        | "swarm.add"
        | "swarm.post"
        | "swarm.read"
        | "swarm.wait"
        | "swarm.check_stall"
        | "swarm.blackboard_graph"
        | "swarm.blackboard_hint"
        | "swarm.blackboard_fact"
        | "swarm.blackboard_intent"
        | "swarm.blackboard_conclude"
        | "swarm.blackboard_abandon"
        | "swarm.blackboard_complete"
        | "swarm.blackboard_control"
        | "swarm.status"
        | "swarm.models"
        | "swarm.model"
        | "swarm.kill"
        | "swarm.channel"
        | "swarm.archive"
        | "swarm.delete"
        | "swarm.action" => {
            let env_swarm_id = env_non_empty("PROSPERO_SWARM_ID");
            let env_swarm_member = env_non_empty("PROSPERO_SWARM_MEMBER");
            let body = build_swarm_action_payload(
                method,
                &params,
                env_swarm_id.as_deref(),
                env_swarm_member.as_deref(),
            )?;
            ensure_swarm_action_ok(client.post("/v1/swarms", body).await?)
        }
        _ => Err(Error::Feature(
            "method_not_found".into(),
            format!("未知控制方法: {method}"),
        )),
    }
}

fn timeout_for(method: &str, params: &Value) -> Duration {
    if matches!(
        method,
        "worker.start"
            | "schedule.run"
            | "bot.task.run"
            | "bot.dispatch"
            | "swarm.create"
            | "swarm.add"
            | "swarm.post"
            | "swarm.model"
            | "swarm.models"
            | "swarm.kill"
            | "swarm.check_stall"
            | "swarm.blackboard_hint"
            | "swarm.blackboard_fact"
            | "swarm.blackboard_intent"
            | "swarm.blackboard_conclude"
            | "swarm.blackboard_control"
            | "swarm.action"
    ) {
        return Duration::from_secs(5 * 60);
    }
    if (method == "mail.check" || method == "mail.ask")
        && params
            .get("wait")
            .and_then(Value::as_bool)
            .unwrap_or(method == "mail.ask")
    {
        return Duration::from_secs(15 * 60 + 5);
    }
    Duration::from_secs(30)
}

fn map_by_id(value: Value) -> Value {
    let Some(items) = value.as_array() else {
        return json!({});
    };
    let mut out = serde_json::Map::new();
    for item in items {
        if let Some(id) = item.get("id").and_then(Value::as_str) {
            out.insert(id.to_owned(), item.clone());
        }
    }
    Value::Object(out)
}

async fn check_messages(client: &ControlClient, params: Value) -> Result<Value> {
    let recipient = required_text(&params, "recipient")?;
    let run_id = optional_text(&params, "runId");
    let wait = params.get("wait").and_then(Value::as_bool).unwrap_or(false);
    let deadline = tokio::time::Instant::now() + Duration::from_secs(15 * 60);
    loop {
        let messages = unread_messages_for(client, &recipient, run_id.as_deref()).await?;
        if messages.as_array().is_some_and(|items| !items.is_empty()) || !wait {
            return Ok(messages);
        }
        if tokio::time::Instant::now() >= deadline {
            return Ok(messages);
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
}

async fn unread_messages_for(
    client: &ControlClient,
    recipient: &str,
    run_id: Option<&str>,
) -> Result<Value> {
    let mut query = vec![format!("recipient={}", query_component(recipient))];
    if let Some(run_id) = run_id {
        query.push(format!("runId={}", query_component(run_id)));
    }
    let messages = client
        .get::<Value>(&format!("/v1/messages/unread?{}", query.join("&")))
        .await?;
    if let Some(ids) = messages.as_array().map(|items| {
        items
            .iter()
            .filter_map(|item| item.get("id").and_then(Value::as_str).map(str::to_owned))
            .collect::<Vec<_>>()
    }) && !ids.is_empty()
    {
        let _: Value = client
            .post("/v1/messages/read", json!({"ids": ids}))
            .await?;
    }
    Ok(messages)
}

async fn ask_message(client: &ControlClient, params: Value) -> Result<Value> {
    let run_id = required_id(&params, "runId")?;
    let from = required_text(&params, "from")?;
    let to = required_text(&params, "to")?;
    let thread_id = format!("thread_{}", uuid::Uuid::new_v4().simple());
    let ask = client
        .post::<Value>(
            "/v1/messages",
            strip_empty(
                json!({
                        "runId": run_id.clone(),
                        "from": from.clone(),
                "to": to,
                "type": "ask",
                "subject": required_text(&params, "subject")?,
                "body": required_text(&params, "body")?,
                        "threadId": thread_id.clone(),
                "taskId": optional_text(&params, "taskId"),
                        }),
                &[],
            ),
        )
        .await?;
    if !params.get("wait").and_then(Value::as_bool).unwrap_or(true) {
        return Ok(json!({"ask": ask, "reply": null}));
    }
    let deadline = tokio::time::Instant::now() + Duration::from_secs(15 * 60);
    loop {
        let messages = client
            .get::<Value>(&format!("/v1/messages?runId={}", query_component(&run_id)))
            .await?;
        let reply = messages.as_array().and_then(|items| {
            items.iter().find(|item| {
                item.get("type").and_then(Value::as_str) == Some("reply")
                    && item.get("threadId").and_then(Value::as_str) == Some(thread_id.as_str())
                    && item.get("to").and_then(Value::as_str) == Some(from.as_str())
            })
        });
        if let Some(reply) = reply {
            if let Some(id) = reply.get("id").and_then(Value::as_str) {
                let _ = client
                    .post::<Value>("/v1/messages/read", json!({"ids": [id]}))
                    .await;
            }
            if let Some(id) = ask.get("id").and_then(Value::as_str) {
                let _ = client
                    .post::<Value>(
                        &format!("/v1/messages/{}/answered", path_component(id)),
                        json!({}),
                    )
                    .await;
            }
            return Ok(json!({"ask": ask, "reply": reply}));
        }
        if tokio::time::Instant::now() >= deadline {
            return Ok(json!({"ask": ask, "reply": null}));
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
}

async fn reply_message(client: &ControlClient, params: Value) -> Result<Value> {
    let run_id = required_id(&params, "runId")?;
    let from = required_text(&params, "from")?;
    let to = required_text(&params, "to")?;
    let thread_id = required_id(&params, "threadId")?;
    let messages = client
        .get::<Value>(&format!("/v1/messages?runId={}", query_component(&run_id)))
        .await?;
    let ask_id = messages.as_array().and_then(|items| {
        items.iter().find_map(|item| {
            (item.get("type").and_then(Value::as_str) == Some("ask")
                && item.get("threadId").and_then(Value::as_str) == Some(thread_id.as_str())
                && item.get("to").and_then(Value::as_str) == Some(from.as_str())
                && item.get("from").and_then(Value::as_str) == Some(to.as_str()))
            .then(|| item.get("id").and_then(Value::as_str).map(str::to_owned))
            .flatten()
        })
    });
    let Some(ask_id) = ask_id else {
        return Err(Error::Feature(
            "thread_not_found".into(),
            format!("找不到提问线程 {thread_id}"),
        ));
    };
    let reply = client
        .post::<Value>(
            "/v1/messages",
            strip_empty(
                json!({
                "runId": run_id,
                "from": from,
                "to": to,
                "type": "reply",
                "subject": required_text(&params, "subject")?,
                "body": required_text(&params, "body")?,
                "threadId": thread_id,
                "taskId": optional_text(&params, "taskId"),
                        }),
                &[],
            ),
        )
        .await?;
    let _ = client
        .post::<Value>(
            &format!("/v1/messages/{}/answered", path_component(&ask_id)),
            json!({}),
        )
        .await;
    Ok(reply)
}

fn required_text(value: &Value, key: &str) -> Result<String> {
    let Some(text) = value.get(key).and_then(Value::as_str) else {
        return Err(Error::Invalid(format!("缺少 {key}")));
    };
    let text = text.trim();
    if text.is_empty()
        || text
            .chars()
            .any(|c| c == '\0' || (c.is_control() && !matches!(c, '\n' | '\r' | '\t')))
    {
        return Err(Error::Invalid(format!("缺少 {key}")));
    }
    Ok(text.to_owned())
}

fn optional_text(value: &Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
}

fn required_id(value: &Value, key: &str) -> Result<String> {
    let text = required_text(value, key)?;
    crate::database::validate_id(&text)?;
    Ok(text)
}

fn required_plugin_id(value: &Value, key: &str) -> Result<String> {
    let text = required_text(value, key)?;
    let mut bytes = text.bytes();
    let Some(first) = bytes.next() else {
        return Err(Error::Invalid(format!("{key} is invalid")));
    };
    if !first.is_ascii_lowercase()
        || text.len() > 64
        || !bytes.all(|byte| {
            byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'.' | b'_' | b'-')
        })
    {
        return Err(Error::Invalid(format!("{key} is invalid")));
    }
    Ok(text)
}

fn required_schedule_id(value: &Value) -> Result<String> {
    let text = required_text(value, "id")?;
    if text.len() > 100
        || !text.as_bytes()[0].is_ascii_alphanumeric()
        || !text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
    {
        return Err(Error::Invalid("定时任务 ID 无效".into()));
    }
    Ok(text)
}

fn string_list(value: &Value, key: &str) -> Result<Vec<String>> {
    match value.get(key) {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(Value::Array(items)) => items
            .iter()
            .map(|item| {
                item.as_str()
                    .filter(|value| !value.trim().is_empty())
                    .map(str::to_owned)
                    .ok_or_else(|| Error::Invalid(format!("{key} must be a string array")))
            })
            .collect(),
        _ => Err(Error::Invalid(format!("{key} must be a string array"))),
    }
}

fn strip_empty(mut value: Value, keys: &[&str]) -> Value {
    if let Some(object) = value.as_object_mut() {
        for key in keys {
            object.remove(*key);
        }
        object.retain(|_, value| !value.is_null());
    }
    value
}

fn path_component(value: &str) -> String {
    url::form_urlencoded::byte_serialize(value.as_bytes()).collect()
}

fn query_component(value: &str) -> String {
    url::form_urlencoded::byte_serialize(value.as_bytes()).collect()
}

pub async fn wait_operation(
    client: &ControlClient,
    id: &str,
    wait: bool,
    timeout: Duration,
) -> Result<Value> {
    crate::database::validate_id(id)?;
    let path = format!("/v1/operations/{}", path_component(id));
    let deadline = tokio::time::Instant::now() + timeout;
    let mut latest = Value::Null;
    loop {
        let request = client.get::<Value>(&path);
        let response = if wait {
            match tokio::time::timeout_at(deadline, request).await {
                Ok(result) => result,
                Err(_) => {
                    return Ok(
                        json!({"operationId": id, "waitTimedOut": true, "location": path, "operation": latest}),
                    );
                }
            }
        } else {
            request.await
        }?;
        if !wait
            || matches!(
                response.get("state").and_then(Value::as_str),
                Some("SUCCEEDED" | "FAILED" | "CANCELLED")
            )
        {
            return Ok(response);
        }
        let delay = response
            .get("retryAfterMs")
            .and_then(Value::as_u64)
            .unwrap_or(250)
            .clamp(100, 5000);
        latest = response;
        if tokio::time::timeout_at(deadline, tokio::time::sleep(Duration::from_millis(delay)))
            .await
            .is_err()
        {
            return Ok(
                json!({"operationId": id, "waitTimedOut": true, "location": path, "operation": latest}),
            );
        }
    }
}

async fn submit_host_delivery(method: &str, params: &Value) -> Result<Value> {
    use crate::execution_host::HostClient;
    use crate::orchestration::reliability::{
        ExecutionIdentity, HostCommand, HostCommandKind, OperationKind, host_command_fingerprint,
        request_fingerprint,
    };
    let socket = std::env::var_os("PROSPERO_EXECUTION_HOST_SOCKET")
        .map(PathBuf::from)
        .ok_or(Error::Conflict)?;
    let token = std::env::var_os("PROSPERO_EXECUTION_HOST_TOKEN_PATH")
        .map(PathBuf::from)
        .ok_or(Error::Conflict)?;
    let raw = std::env::var("PROSPERO_EXECUTION_IDENTITY_JSON")
        .map_err(|_| Error::Invalid("Host execution identity is missing".into()))?;
    if raw.len() > 16384 {
        return Err(Error::Invalid(
            "Host execution identity exceeds limit".into(),
        ));
    }
    let identity: ExecutionIdentity = serde_json::from_str(&raw)?;
    if required_id(params, "taskId")? != identity.task_id {
        return Err(Error::Forbidden);
    }
    let body = required_text(params, "body")?;
    crate::database::validate_text(&body, 8192, false)?;
    let payload = json!({"success":method=="task.done","outcome":body});
    let operation_id = optional_text(params, "operationId").unwrap_or_else(|| {
        format!(
            "submission-{}",
            request_fingerprint(
                OperationKind::Result,
                1,
                &json!({"identity":identity,"payload":payload})
            )
        )
    });
    crate::database::validate_id(&operation_id)?;
    let command_id = format!(
        "result-{}",
        request_fingerprint(
            OperationKind::Result,
            1,
            &json!({"operationId":operation_id,"identity":identity})
        )
    );
    let host = identity.host.clone().ok_or(Error::Conflict)?;
    let client = HostClient::from_token_file_for_host(socket, token, host)?;
    let mut command = HostCommand {
        command_id: command_id.clone(),
        operation_id: operation_id.clone(),
        identity,
        kind: HostCommandKind::Result,
        fingerprint: String::new(),
        payload: payload.to_string(),
    };
    command.fingerprint = host_command_fingerprint(&command)?;
    let receipt=tokio::time::timeout(Duration::from_secs(5),client.command(command)).await
        .map_err(|_|Error::Feature("delivery_outcome_unknown".into(),format!("delivery {operation_id} has unknown receipt; query Host command {command_id} before retrying")))?
        .map_err(|error|Error::Feature("delivery_outcome_unknown".into(),format!("delivery {operation_id} remains queryable as Host command {command_id}: {error}")))?;
    Ok(
        json!({"operationId":operation_id,"submissionId":operation_id,"commandId":command_id,"receiptState":"RECEIVED","businessAccepted":false,"receipt":receipt}),
    )
}

async fn fetch_cross_model_child_sources(client: &ControlClient, home: &Path) -> Result<Value> {
    crate::cross_model_tool::refresh_codex_skills_in_daemon_home(home);
    let sources: Value = client
        .post(
            "/v1/model-sources",
            json!({"type":"model.source.action","requestId":"cli-cross-model-sources","action":{"kind":"list"}}),
        )
        .await?;
    let items = sources
        .get("sources")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default()
        .into_iter()
        .filter_map(|source| {
            let enabled = source
                .get("enabled")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            if !enabled {
                return None;
            }
            let source_id = source.get("id").and_then(Value::as_str)?;
            let revision = source.get("revision").and_then(Value::as_i64)?;
            let name = source
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or(source_id);
            let routes = source
                .get("routes")
                .and_then(Value::as_array)?
                .iter()
                .filter_map(|route| {
                    if !route
                        .get("enabled")
                        .and_then(Value::as_bool)
                        .unwrap_or(false)
                        || route.pointer("/modelCapabilities/tools") == Some(&Value::Bool(false))
                    {
                        return None;
                    }
                    let protocol = route.get("protocol").and_then(Value::as_str)?;
                    let agent = match protocol {
                        "anthropic" => "claude",
                        "openai_chat_completions" => "opencode",
                        "openai_responses" => "codex",
                        _ => return None,
                    };
                    Some(json!({
                        "sourceId": source_id,
                        "sourceName": name,
                        "revision": revision,
                        "routeId": route.get("id"),
                        "routeName": route.get("name"),
                        "model": route.get("model"),
                        "agent": agent,
                        "yolo": true,
                    }))
                })
                .collect::<Vec<_>>();
            Some(routes)
        })
        .flatten()
        .collect::<Vec<_>>();

    let accounts_raw = client
        .post::<Value>(
            "/v1/accounts",
            json!({"type":"agent.accounts.list","requestId":"cli-cross-model-accounts"}),
        )
        .await
        .unwrap_or_else(|_| json!({}));
    let eligible_rows = accounts_raw
        .get("accounts")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default()
        .into_iter()
        .filter(|row| {
            let status = row.get("status").and_then(Value::as_str);
            if !matches!(status, Some("signed_in" | "ready")) {
                return false;
            }
            if row.get("apiProfile").is_some_and(|v| !v.is_null())
                || row.get("modelSource").is_some_and(|v| !v.is_null())
                || row.get("authMode").and_then(Value::as_str) == Some("api_profile")
            {
                return false;
            }
            true
        })
        .collect::<Vec<_>>();

    let fast_client = client.clone().with_timeout(Duration::from_secs(4));
    let account_futures = eligible_rows.into_iter().map(|row| {
        let fast_client = fast_client.clone();
        async move {
            let account_id = row
                .get("id")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned();
            let agent = row
                .get("agent")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned();
            let launch_path = match agent.as_str() {
                "agy" => Some("/v1/launch/models?agent=agy".to_owned()),
                "codex" | "claude" | "pi" | "deepseek" => Some(format!(
                    "/v1/launch/models?agent={}&accountId={}",
                    query_component(&agent),
                    query_component(&account_id),
                )),
                _ => None,
            };
            let models = if let Some(path) = launch_path
                && let Ok(catalog) = fast_client.get::<Value>(&path).await
            {
                catalog
                    .get("models")
                    .and_then(Value::as_array)
                    .map(|entries| {
                        entries
                            .iter()
                            .filter_map(|entry| {
                                let id = entry.get("id")?.as_str()?;
                                Some(json!({
                                    "id": id,
                                    "label": entry.get("label").and_then(Value::as_str).unwrap_or(id),
                                    "supportedEfforts": entry.get("supportedEfforts").cloned().unwrap_or_else(|| json!([])),
                                    "defaultEffort": entry.get("defaultEffort").cloned().unwrap_or(Value::Null),
                                }))
                            })
                            .collect::<Vec<_>>()
                    })
                    .unwrap_or_default()
            } else {
                Vec::new()
            };
            json!({
                "accountId": account_id,
                "name": row.get("name").cloned().unwrap_or(Value::Null),
                "agent": agent,
                "authMethod": row.get("authMethod").or_else(|| row.get("authMode")).cloned().unwrap_or(Value::Null),
                "default": row.get("isDefault").cloned().unwrap_or(Value::Bool(false)),
                "yolo": true,
                "models": models,
            })
        }
    });
    let accounts = futures_util::future::join_all(account_futures).await;

    let sessions_raw = client
        .get::<Value>("/v1/sessions?limit=50")
        .await
        .unwrap_or_else(|_| json!({}));
    let mut workspace_set = std::collections::BTreeSet::new();
    if let Some(rows) = sessions_raw.get("items").and_then(Value::as_array) {
        for row in rows {
            if let Some(ws) = row
                .get("workspace")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|ws| !ws.is_empty())
            {
                workspace_set.insert(ws.to_owned());
            }
        }
    }
    for candidate in [
        home.join("desktop-state.json"),
        std::env::var_os("HOME")
            .map(|h| {
                PathBuf::from(h)
                    .join(".prospero")
                    .join("desktop-state.json")
            })
            .unwrap_or_default(),
    ] {
        if let Ok(raw) = fs::read_to_string(&candidate)
            && let Ok(parsed) = serde_json::from_str::<Value>(&raw)
            && let Some(projects) = parsed.get("projects").and_then(Value::as_array)
        {
            for project in projects {
                if let Some(ws) = project.as_str().map(str::trim).filter(|ws| !ws.is_empty()) {
                    workspace_set.insert(ws.to_owned());
                }
            }
        }
    }
    let workspaces = workspace_set.into_iter().collect::<Vec<_>>();
    Ok(json!({
        "items": items,
        "accounts": accounts,
        "workspaces": workspaces,
        "hint": "Start with subscription/native account (e.g. Antigravity agy, Codex, Claude, Pi, DeepSeek): prospero child start --agent <codex|claude|opencode|pi|deepseek|agy> [--account <accountId>] [--model <model>] [--effort <effort>] [--workspace <path>] --task <task>. Start with API model source: prospero child start --source <sourceId> --route <routeId> --revision <revision> --agent <agent> [--workspace <path>] --task <task>. Inspect: prospero child list|get|logs|result. Guide a running child: prospero child message --child <sessionId> --text <text>. Continue an existing completed child: prospero child follow-up --child <sessionId> --task <task>. Stop: prospero child cancel --child <sessionId>. Re-deliver: prospero child redeliver --child <sessionId>. Mark processed: prospero child ack --child <sessionId>. Recheck later: prospero child check --after <seconds>. Children always use YOLO auto-approval."
    }))
}

fn env_non_empty(key: &str) -> Option<String> {
    std::env::var(key)
        .ok()
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty())
}

fn resolve_swarm_id(params: &Value, env_swarm_id: Option<&str>) -> Result<String> {
    let swarm_id = optional_text(params, "swarmId")
        .or_else(|| {
            env_swarm_id
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_owned)
        })
        .ok_or_else(|| {
            Error::Invalid("缺少 swarmId（请传入 --swarm 或设置 PROSPERO_SWARM_ID）".into())
        })?;
    crate::database::validate_id(&swarm_id)?;
    Ok(swarm_id)
}

fn resolve_swarm_member(
    params: &Value,
    key: &str,
    env_swarm_member: Option<&str>,
) -> Option<String> {
    optional_text(params, key).or_else(|| {
        env_swarm_member
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_owned)
    })
}

fn build_swarm_get_path(params: &Value, env_swarm_id: Option<&str>) -> Result<String> {
    let swarm_id = resolve_swarm_id(params, env_swarm_id)?;
    let since_seq = params.get("sinceSeq").and_then(Value::as_u64);
    Ok(match since_seq {
        Some(seq) => format!("/v1/swarms/{}?sinceSeq={seq}", path_component(&swarm_id)),
        None => format!("/v1/swarms/{}", path_component(&swarm_id)),
    })
}

fn normalize_swarm_overview(value: Option<&Value>) -> Result<Value> {
    let Some(obj) = value.and_then(Value::as_object) else {
        return Err(Error::Invalid("缺少 overview 对象".into()));
    };
    let goal_title = match obj.get("goalTitle") {
        None | Some(Value::Null) => String::new(),
        Some(Value::String(text)) => text.clone(),
        _ => return Err(Error::Invalid("overview.goalTitle 必须为字符串".into())),
    };
    let goal_line = match obj.get("goalLine") {
        None | Some(Value::Null) => String::new(),
        Some(Value::String(text)) => text.clone(),
        _ => return Err(Error::Invalid("overview.goalLine 必须为字符串".into())),
    };
    let tasks = match obj.get("tasks") {
        None | Some(Value::Null) => serde_json::Map::new(),
        Some(Value::Object(map)) => {
            for (k, v) in map {
                if k.trim().is_empty() || !v.is_string() {
                    return Err(Error::Invalid("overview.tasks 值必须为字符串".into()));
                }
            }
            map.clone()
        }
        _ => return Err(Error::Invalid("overview.tasks 必须为对象".into())),
    };
    let threads = match obj.get("threads") {
        None | Some(Value::Null) => Vec::new(),
        Some(Value::Array(items)) => {
            let mut out = Vec::with_capacity(items.len());
            for item in items {
                let Some(thread) = item.as_object() else {
                    return Err(Error::Invalid("overview.threads 元素必须为对象".into()));
                };
                let id = thread
                    .get("id")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| Error::Invalid("overview.threads[].id 不能为空".into()))?;
                let title = thread
                    .get("title")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| Error::Invalid("overview.threads[].title 不能为空".into()))?;
                let goal = match thread.get("goal") {
                    None | Some(Value::Null) => String::new(),
                    Some(Value::String(text)) => text.clone(),
                    _ => {
                        return Err(Error::Invalid(
                            "overview.threads[].goal 必须为字符串".into(),
                        ));
                    }
                };
                let thread_tasks = match thread.get("tasks") {
                    None | Some(Value::Null) => Vec::new(),
                    Some(Value::Array(arr)) => arr
                        .iter()
                        .map(|t| {
                            t.as_str().map(str::to_owned).ok_or_else(|| {
                                Error::Invalid("overview.threads[].tasks 必须为字符串数组".into())
                            })
                        })
                        .collect::<Result<Vec<_>>>()?,
                    _ => return Err(Error::Invalid("overview.threads[].tasks 必须为数组".into())),
                };
                out.push(json!({
                    "id": id,
                    "title": title,
                    "goal": goal,
                    "tasks": thread_tasks,
                }));
            }
            out
        }
        _ => return Err(Error::Invalid("overview.threads 必须为数组".into())),
    };
    Ok(json!({
        "goalTitle": goal_title,
        "goalLine": goal_line,
        "tasks": tasks,
        "threads": threads,
    }))
}

fn build_swarm_action_payload(
    method: &str,
    params: &Value,
    env_swarm_id: Option<&str>,
    env_swarm_member: Option<&str>,
) -> Result<Value> {
    match method {
        "swarm.create" => {
            let mut body = strip_empty(
                json!({
                    "kind": "create",
                    "title": optional_text(params, "title"),
                    "goal": required_text(params, "goal")?,
                    "workspace": required_text(params, "workspace")?,
                    "agent": optional_text(params, "agent").unwrap_or_else(|| "codex".into()),
                    "accountId": optional_text(params, "accountId"),
                    "model": optional_text(params, "model"),
                    "effort": optional_text(params, "effort"),
                    "sourceId": optional_text(params, "sourceId"),
                    "routeId": optional_text(params, "routeId"),
                    "revision": params.get("revision").and_then(Value::as_i64),
                    "initialPrompt": optional_text(params, "initialPrompt"),
                    "mode": optional_text(params, "mode"),
                    "origin": optional_text(params, "origin"),
                    "monitorEnabled": params.get("monitorEnabled").and_then(Value::as_bool),
                }),
                &[],
            );
            if let Some(cfg) = params.get("blackboardConfig").filter(|v| v.is_object())
                && let Some(obj) = body.as_object_mut()
            {
                obj.insert("blackboardConfig".into(), cfg.clone());
            }
            let hints = string_list(params, "initialHints")?;
            if !hints.is_empty()
                && let Some(obj) = body.as_object_mut()
            {
                obj.insert("initialHints".into(), json!(hints));
            }
            Ok(body)
        }
        "swarm.title" => Ok(strip_empty(
            json!({
                "kind": "title",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "title": required_text(params, "title")?,
                "caller": resolve_swarm_member(params, "caller", env_swarm_member),
            }),
            &[],
        )),
        "swarm.overview_set" | "swarm.overview" => Ok(strip_empty(
            json!({
                "kind": "overview_set",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "overview": normalize_swarm_overview(params.get("overview"))?,
                "caller": resolve_swarm_member(params, "caller", env_swarm_member),
            }),
            &[],
        )),
        "swarm.add" => {
            let workspace = optional_text(params, "workspace");
            if let Some(ws) = workspace.as_deref()
                && !matches!(ws, "inherit" | "share" | "branch")
            {
                return Err(Error::Invalid(
                    "--workspace 仅支持 inherit、share 或 branch".into(),
                ));
            }
            let n = match params.get("n") {
                None | Some(Value::Null) => None,
                Some(v) => {
                    let count = v
                        .as_u64()
                        .filter(|c| *c >= 1)
                        .ok_or_else(|| Error::Invalid("--n 必须为正整数".into()))?;
                    Some(count)
                }
            };
            let tasks = string_list(params, "tasks")?;
            let channels = string_list(params, "channels")?;
            let mut body = strip_empty(
                json!({
                    "kind": "add",
                    "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                    "name": required_text(params, "name")?,
                    "brief": required_text(params, "brief")?,
                    "agent": optional_text(params, "agent"),
                    "accountId": optional_text(params, "accountId"),
                    "model": optional_text(params, "model"),
                    "effort": optional_text(params, "effort"),
                    "sourceId": optional_text(params, "sourceId"),
                    "routeId": optional_text(params, "routeId"),
                    "revision": params.get("revision").and_then(Value::as_i64),
                    "workspace": workspace,
                    "fork": optional_text(params, "fork"),
                    "n": n,
                    "addedBy": resolve_swarm_member(params, "addedBy", env_swarm_member),
                }),
                &[],
            );
            if !tasks.is_empty()
                && let Some(obj) = body.as_object_mut()
            {
                obj.insert("tasks".into(), json!(tasks));
            }
            if !channels.is_empty()
                && let Some(obj) = body.as_object_mut()
            {
                obj.insert("channels".into(), json!(channels));
            }
            Ok(body)
        }
        "swarm.post" => Ok(strip_empty(
            json!({
                "kind": "post",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "channel": optional_text(params, "channel"),
                "author": resolve_swarm_member(params, "author", env_swarm_member),
                "text": required_text(params, "text")?,
            }),
            &[],
        )),
        "swarm.read" => {
            let mut body = strip_empty(
                json!({
                    "kind": "read",
                    "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                    "channel": optional_text(params, "channel"),
                    "sinceSeq": params.get("sinceSeq").and_then(Value::as_u64),
                    "limit": params.get("limit").and_then(Value::as_u64),
                    "status": params.get("status").and_then(Value::as_bool),
                }),
                &[],
            );
            if let Some(seqs) = params.get("seqs").and_then(Value::as_array) {
                let parsed: Vec<i64> = seqs.iter().filter_map(Value::as_i64).collect();
                if !parsed.is_empty()
                    && let Some(obj) = body.as_object_mut()
                {
                    obj.insert("seqs".into(), json!(parsed));
                }
            }
            Ok(body)
        }
        "swarm.wait" => Ok(strip_empty(
            json!({
                "kind": "wait",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "member": resolve_swarm_member(params, "member", env_swarm_member),
                "sinceSeq": params.get("sinceSeq").and_then(Value::as_i64).unwrap_or(0),
                "mentionsOnly": params.get("mentionsOnly").and_then(Value::as_bool),
            }),
            &[],
        )),
        "swarm.check_stall" => Ok(strip_empty(
            json!({
                "kind": "check_stall",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "forcePost": params.get("forcePost").and_then(Value::as_bool),
            }),
            &[],
        )),
        "swarm.blackboard_graph" => Ok(json!({
            "kind": "blackboard_graph",
            "swarmId": resolve_swarm_id(params, env_swarm_id)?,
        })),
        "swarm.blackboard_hint" => Ok(strip_empty(
            json!({
                "kind": "blackboard_hint",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "content": required_text(params, "content")?,
                "creator": resolve_swarm_member(params, "creator", env_swarm_member),
            }),
            &[],
        )),
        "swarm.blackboard_fact" => Ok(strip_empty(
            json!({
                "kind": "blackboard_fact",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "description": required_text(params, "description")?,
                "creator": resolve_swarm_member(params, "creator", env_swarm_member),
            }),
            &[],
        )),
        "swarm.blackboard_intent" => Ok(strip_empty(
            json!({
                "kind": "blackboard_intent",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "fromFacts": string_list(params, "fromFacts")?,
                "description": required_text(params, "description")?,
                "creator": resolve_swarm_member(params, "creator", env_swarm_member),
            }),
            &[],
        )),
        "swarm.blackboard_conclude" => Ok(strip_empty(
            json!({
                "kind": "blackboard_conclude",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "intentId": required_text(params, "intentId")?,
                "description": optional_text(params, "description"),
                "creator": resolve_swarm_member(params, "creator", env_swarm_member),
                "forcePrompt": params.get("forcePrompt").and_then(Value::as_bool),
            }),
            &[],
        )),
        "swarm.blackboard_abandon" => Ok(strip_empty(
            json!({
                "kind": "blackboard_abandon",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "intentId": required_text(params, "intentId")?,
                "reason": optional_text(params, "reason"),
            }),
            &[],
        )),
        "swarm.blackboard_complete" => Ok(strip_empty(
            json!({
                "kind": "blackboard_complete",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "fromFacts": string_list(params, "fromFacts")?,
                "description": required_text(params, "description")?,
                "creator": resolve_swarm_member(params, "creator", env_swarm_member),
            }),
            &[],
        )),
        "swarm.blackboard_control" => {
            let op = required_text(params, "op")?;
            if !matches!(
                op.as_str(),
                "pause" | "resume" | "trigger_reason" | "update_config"
            ) {
                return Err(Error::Invalid(
                    "--op 仅支持 pause、resume、trigger_reason 或 update_config".into(),
                ));
            }
            let mut body = strip_empty(
                json!({
                    "kind": "blackboard_control",
                    "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                    "op": op,
                }),
                &[],
            );
            if let Some(cfg) = params.get("config").filter(|v| v.is_object())
                && let Some(obj) = body.as_object_mut()
            {
                obj.insert("config".into(), cfg.clone());
            }
            Ok(body)
        }
        "swarm.status" => Ok(json!({
            "kind": "status",
            "swarmId": resolve_swarm_id(params, env_swarm_id)?,
        })),
        "swarm.models" => Ok(strip_empty(
            json!({
                "kind": "models",
                "workspace": optional_text(params, "workspace"),
            }),
            &[],
        )),
        "swarm.model" => Ok(strip_empty(
            json!({
                "kind": "model",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "name": required_text(params, "name")?,
                "model": required_text(params, "model")?,
                "effort": optional_text(params, "effort"),
                "agent": optional_text(params, "agent"),
                "accountId": optional_text(params, "accountId"),
                "reason": optional_text(params, "reason"),
                "caller": resolve_swarm_member(params, "caller", env_swarm_member),
                "force": params.get("force").and_then(Value::as_bool),
            }),
            &[],
        )),
        "swarm.kill" => Ok(strip_empty(
            json!({
                "kind": "kill",
                "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                "name": required_text(params, "name")?,
                "forceCleanupWorktree": params.get("forceCleanupWorktree").and_then(Value::as_bool),
                "caller": resolve_swarm_member(params, "caller", env_swarm_member),
            }),
            &[],
        )),
        "swarm.channel" => {
            let op = required_text(params, "op")?;
            if !matches!(
                op.as_str(),
                "create" | "list" | "subscribe" | "unsubscribe" | "archive"
            ) {
                return Err(Error::Invalid(
                    "--op 仅支持 create、list、subscribe、unsubscribe 或 archive".into(),
                ));
            }
            let name = if matches!(op.as_str(), "subscribe" | "unsubscribe") {
                resolve_swarm_member(params, "name", env_swarm_member)
            } else {
                optional_text(params, "name")
            };
            Ok(strip_empty(
                json!({
                    "kind": "channel",
                    "swarmId": resolve_swarm_id(params, env_swarm_id)?,
                    "op": op,
                    "channel": optional_text(params, "channel"),
                    "topic": optional_text(params, "topic"),
                    "name": name,
                }),
                &[],
            ))
        }
        "swarm.archive" => Ok(json!({
            "kind": "archive",
            "swarmId": resolve_swarm_id(params, env_swarm_id)?,
        })),
        "swarm.delete" => Ok(json!({
            "kind": "delete",
            "swarmId": resolve_swarm_id(params, env_swarm_id)?,
        })),
        "swarm.action" => {
            let kind = required_text(params, "kind")?;
            let mut body = params.clone();
            if !matches!(kind.as_str(), "list" | "create" | "models")
                && let Some(obj) = body.as_object_mut()
                && optional_text(params, "swarmId").is_none()
            {
                let swarm_id = resolve_swarm_id(params, env_swarm_id)?;
                obj.insert("swarmId".into(), json!(swarm_id));
            }
            Ok(strip_empty(body, &[]))
        }
        _ => Err(Error::Feature(
            "method_not_found".into(),
            format!("未知控制方法: {method}"),
        )),
    }
}

#[cfg(test)]
mod operation_wait_tests {
    use super::*;
    use axum::{Json, Router, routing::get};
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    async fn fixture(
        state: &'static str,
        count: Arc<AtomicUsize>,
    ) -> (ControlClient, tokio::task::JoinHandle<()>) {
        let router = Router::new().route(
            "/v1/operations/op-test",
            get(move || {
                let count = count.clone();
                async move {
                    count.fetch_add(1, Ordering::SeqCst);
                    Json(json!({"operationId":"op-test", "state":state, "retryAfterMs":100}))
                }
            }),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let client = ControlClient {
            base_url: format!("http://{}", listener.local_addr().unwrap()),
            token: "test".into(),
            timeout: Duration::from_secs(1),
        };
        let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
        (client, server)
    }

    #[tokio::test]
    async fn timeout_preserves_unknown_operation_without_mutation() {
        let count = Arc::new(AtomicUsize::new(0));
        let (client, server) = fixture("OUTCOME_UNKNOWN", count.clone()).await;
        let result = wait_operation(&client, "op-test", true, Duration::from_millis(180))
            .await
            .unwrap();
        assert_eq!(result["waitTimedOut"], true);
        assert_eq!(result["operationId"], "op-test");
        assert_eq!(result["operation"]["state"], "OUTCOME_UNKNOWN");
        assert!(count.load(Ordering::SeqCst) <= 2);
        server.abort();
    }

    #[tokio::test]
    async fn completed_operation_returns_without_polling() {
        let count = Arc::new(AtomicUsize::new(0));
        let (client, server) = fixture("SUCCEEDED", count.clone()).await;
        let result = wait_operation(&client, "op-test", true, Duration::from_secs(1))
            .await
            .unwrap();
        assert_eq!(result["state"], "SUCCEEDED");
        assert_eq!(count.load(Ordering::SeqCst), 1);
        server.abort();
    }

    #[tokio::test]
    async fn query_without_wait_returns_unknown_immediately() {
        let count = Arc::new(AtomicUsize::new(0));
        let (client, server) = fixture("OUTCOME_UNKNOWN", count.clone()).await;
        let result = wait_operation(&client, "op-test", false, Duration::ZERO)
            .await
            .unwrap();
        assert_eq!(result["state"], "OUTCOME_UNKNOWN");
        assert_eq!(count.load(Ordering::SeqCst), 1);
        server.abort();
    }

    #[tokio::test]
    async fn child_sources_includes_signed_in_agy_subscription_and_models() {
        use axum::routing::post;
        let router = Router::new()
            .route(
                "/v1/model-sources",
                post(|| async {
                    Json(json!({
                        "sources": [{
                            "id": "src-api",
                            "name": "Antigravity API Proxy",
                            "revision": 2,
                            "enabled": true,
                            "routes": [{
                                "id": "rt-flash",
                                "name": "antigravity/gemini-3.8-flash",
                                "model": "antigravity/gemini-3.8-flash",
                                "protocol": "openai_chat_completions",
                                "enabled": true,
                                "modelCapabilities": { "tools": true }
                            }]
                        }]
                    }))
                }),
            )
            .route(
                "/v1/accounts",
                post(|| async {
                    Json(json!({
                        "ok": true,
                        "accounts": [
                            {
                                "id": "native-agy",
                                "agent": "agy",
                                "name": "Antigravity 订阅",
                                "managed": false,
                                "isDefault": true,
                                "status": "signed_in",
                                "authMethod": "Antigravity 订阅"
                            },
                            {
                                "id": "acct-api",
                                "agent": "opencode",
                                "name": "API Profile",
                                "managed": true,
                                "isDefault": false,
                                "status": "signed_in",
                                "apiProfile": { "model": "antigravity/gemini-3.8-flash" }
                            },
                            {
                                "id": "native-pi",
                                "agent": "pi",
                                "name": "本机默认",
                                "managed": false,
                                "isDefault": true,
                                "status": "signed_out"
                            }
                        ]
                    }))
                }),
            )
            .route(
                "/v1/launch/models",
                get(|| async {
                    Json(json!({
                        "models": [
                            {
                                "id": "gemini-4-argon",
                                "label": "Gemini 4 Argon",
                                "supportedEfforts": ["low", "medium", "high"],
                                "defaultEffort": "medium"
                            }
                        ]
                    }))
                }),
            )
            .route("/v1/sessions", get(|| async { Json(json!({"items": []})) }));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let client = ControlClient {
            base_url: format!("http://{}", listener.local_addr().unwrap()),
            token: "test".into(),
            timeout: Duration::from_secs(2),
        };
        let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });

        let home = tempfile::tempdir().unwrap();
        let codex_home = home.path().join("agent-accounts/codex/native-codex");
        std::fs::create_dir_all(codex_home.join("skills/prospero-cross-model")).unwrap();
        std::fs::write(
            codex_home.join("skills/prospero-cross-model/SKILL.md"),
            "stale skill",
        )
        .unwrap();

        let out = fetch_cross_model_child_sources(&client, home.path())
            .await
            .unwrap();
        let accounts = out["accounts"].as_array().unwrap();
        assert_eq!(accounts.len(), 1);
        assert_eq!(accounts[0]["accountId"], "native-agy");
        assert_eq!(accounts[0]["agent"], "agy");
        assert_eq!(accounts[0]["models"][0]["id"], "gemini-4-argon");
        assert_eq!(
            accounts[0]["models"][0]["supportedEfforts"],
            json!(["low", "medium", "high"])
        );

        let refreshed_skill =
            std::fs::read_to_string(codex_home.join("skills/prospero-cross-model/SKILL.md"))
                .unwrap();
        assert!(refreshed_skill.contains("--agent agy"));
        server.abort();
    }

    #[test]
    fn required_text_allows_newlines_and_ensure_bot_action_checks_ok() {
        let payload = json!({
            "content": "line one\nline two\tindented\r\n",
            "bad": "hello\u{0007}bell"
        });
        assert_eq!(
            required_text(&payload, "content").unwrap(),
            "line one\nline two\tindented"
        );
        assert!(required_text(&payload, "bad").is_err());

        assert!(ensure_bot_action_ok(json!({ "ok": true, "bots": [] })).is_ok());
        let err = ensure_bot_action_ok(json!({
            "ok": false,
            "error": { "code": "forbidden", "message": "无权操作" }
        }))
        .unwrap_err();
        assert!(err.to_string().contains("无权操作"));

        assert_eq!(
            timeout_for("bot.dispatch", &json!({})),
            Duration::from_secs(300)
        );
        assert_eq!(
            timeout_for("bot.task.run", &json!({})),
            Duration::from_secs(300)
        );
    }
}

#[cfg(test)]
mod swarm_tests {
    use super::*;
    use axum::{Json, Router, extract::Query, routing::get};
    use std::collections::HashMap;
    use std::sync::{Arc, Mutex};

    #[test]
    fn swarm_payloads_serialize_all_variants_and_env_defaults() {
        // create
        let create = build_swarm_action_payload(
            "swarm.create",
            &json!({
                "title": "Daemon Rewrite",
                "goal": "Implement swarm engine",
                "workspace": "/Users/test/repo",
                "agent": "claude",
                "accountId": "acct-1",
                "model": "claude-sonnet-4-6",
                "effort": "high",
                "initialPrompt": "Start immediately",
            }),
            None,
            None,
        )
        .unwrap();
        assert_eq!(
            create,
            json!({
                "kind": "create",
                "title": "Daemon Rewrite",
                "goal": "Implement swarm engine",
                "workspace": "/Users/test/repo",
                "agent": "claude",
                "accountId": "acct-1",
                "model": "claude-sonnet-4-6",
                "effort": "high",
                "initialPrompt": "Start immediately",
            })
        );

        // get path with env default and sinceSeq
        assert_eq!(
            build_swarm_get_path(&json!({ "sinceSeq": 12 }), Some("swm_env")).unwrap(),
            "/v1/swarms/swm_env?sinceSeq=12"
        );
        // explicit swarmId overrides env
        assert_eq!(
            build_swarm_get_path(&json!({ "swarmId": "swm_explicit" }), Some("swm_env")).unwrap(),
            "/v1/swarms/swm_explicit"
        );
        // missing both errors
        assert!(build_swarm_get_path(&json!({}), None).is_err());

        // title
        let title = build_swarm_action_payload(
            "swarm.title",
            &json!({ "title": "New Title" }),
            Some("swm_1"),
            None,
        )
        .unwrap();
        assert_eq!(
            title,
            json!({ "kind": "title", "swarmId": "swm_1", "title": "New Title" })
        );

        // overview_set
        let overview = build_swarm_action_payload(
            "swarm.overview_set",
            &json!({
                "overview": {
                    "goalTitle": "Swarm Goal",
                    "goalLine": "Build full swarm mode",
                    "tasks": { "daemon-cli": "Implement CLI" },
                    "threads": [{ "id": "t1", "title": "CLI", "goal": "Prospero CLI", "tasks": ["prospero.rs"] }]
                }
            }),
            Some("swm_1"),
            None,
        )
        .unwrap();
        assert_eq!(overview["kind"], "overview_set");
        assert_eq!(overview["swarmId"], "swm_1");
        assert_eq!(overview["overview"]["goalTitle"], "Swarm Goal");
        assert_eq!(overview["overview"]["tasks"]["daemon-cli"], "Implement CLI");
        assert_eq!(overview["overview"]["threads"][0]["id"], "t1");

        // add with PROSPERO_SWARM_ID and PROSPERO_SWARM_MEMBER defaults
        let add = build_swarm_action_payload(
            "swarm.add",
            &json!({
                "name": "worker",
                "brief": "Implement modules",
                "agent": "codex",
                "workspace": "share",
                "fork": "coordinator",
                "n": 2,
                "tasks": ["slice A", "slice B"],
                "channels": ["main", "backend"],
            }),
            Some("swm_1"),
            Some("coordinator"),
        )
        .unwrap();
        assert_eq!(
            add,
            json!({
                "kind": "add",
                "swarmId": "swm_1",
                "name": "worker",
                "brief": "Implement modules",
                "agent": "codex",
                "workspace": "share",
                "fork": "coordinator",
                "n": 2,
                "tasks": ["slice A", "slice B"],
                "channels": ["main", "backend"],
                "addedBy": "coordinator",
            })
        );

        // post with env defaults
        let post = build_swarm_action_payload(
            "swarm.post",
            &json!({ "channel": "main", "text": "@verifier check #4" }),
            Some("swm_1"),
            Some("daemon-cli"),
        )
        .unwrap();
        assert_eq!(
            post,
            json!({
                "kind": "post",
                "swarmId": "swm_1",
                "channel": "main",
                "author": "daemon-cli",
                "text": "@verifier check #4",
            })
        );

        // post explicit author overrides env
        let post_override = build_swarm_action_payload(
            "swarm.post",
            &json!({ "swarmId": "swm_2", "author": "verifier", "text": "lgtm" }),
            Some("swm_1"),
            Some("daemon-cli"),
        )
        .unwrap();
        assert_eq!(post_override["swarmId"], "swm_2");
        assert_eq!(post_override["author"], "verifier");

        // read
        let read = build_swarm_action_payload(
            "swarm.read",
            &json!({ "channel": "main", "sinceSeq": 5, "limit": 20 }),
            Some("swm_1"),
            None,
        )
        .unwrap();
        assert_eq!(
            read,
            json!({ "kind": "read", "swarmId": "swm_1", "channel": "main", "sinceSeq": 5, "limit": 20 })
        );

        // status
        let status =
            build_swarm_action_payload("swarm.status", &json!({}), Some("swm_1"), None).unwrap();
        assert_eq!(status, json!({ "kind": "status", "swarmId": "swm_1" }));

        // models
        let models = build_swarm_action_payload(
            "swarm.models",
            &json!({ "workspace": "/Users/test/repo" }),
            None,
            None,
        )
        .unwrap();
        assert_eq!(
            models,
            json!({ "kind": "models", "workspace": "/Users/test/repo" })
        );

        // model switch
        let model_switch = build_swarm_action_payload(
            "swarm.model",
            &json!({
                "name": "worker-1",
                "model": "gpt-5.4",
                "effort": "high",
                "reason": "quota"
            }),
            Some("swm_1"),
            None,
        )
        .unwrap();
        assert_eq!(
            model_switch,
            json!({
                "kind": "model",
                "swarmId": "swm_1",
                "name": "worker-1",
                "model": "gpt-5.4",
                "effort": "high",
                "reason": "quota",
            })
        );

        // kill
        let kill = build_swarm_action_payload(
            "swarm.kill",
            &json!({ "name": "worker-1", "forceCleanupWorktree": true }),
            Some("swm_1"),
            None,
        )
        .unwrap();
        assert_eq!(
            kill,
            json!({
                "kind": "kill",
                "swarmId": "swm_1",
                "name": "worker-1",
                "forceCleanupWorktree": true,
            })
        );

        // channel subscribe uses env member default when --name omitted
        let channel_sub = build_swarm_action_payload(
            "swarm.channel",
            &json!({ "op": "subscribe", "channel": "backend" }),
            Some("swm_1"),
            Some("daemon-cli"),
        )
        .unwrap();
        assert_eq!(
            channel_sub,
            json!({
                "kind": "channel",
                "swarmId": "swm_1",
                "op": "subscribe",
                "channel": "backend",
                "name": "daemon-cli",
            })
        );

        // archive & delete
        assert_eq!(
            build_swarm_action_payload("swarm.archive", &json!({}), Some("swm_1"), None).unwrap(),
            json!({ "kind": "archive", "swarmId": "swm_1" })
        );
        assert_eq!(
            build_swarm_action_payload("swarm.delete", &json!({}), Some("swm_1"), None).unwrap(),
            json!({ "kind": "delete", "swarmId": "swm_1" })
        );

        // AGY parity & Cairn blackboard payloads
        let bb_create = build_swarm_action_payload(
            "swarm.create",
            &json!({
                "goal": "Explore architecture",
                "workspace": "/tmp/ws",
                "mode": "blackboard",
                "origin": "Initial baseline",
                "monitorEnabled": false,
                "initialHints": ["Hint 1"]
            }),
            None,
            None,
        )
        .unwrap();
        assert_eq!(bb_create["mode"], "blackboard");
        assert_eq!(bb_create["monitorEnabled"], false);
        assert_eq!(bb_create["initialHints"], json!(["Hint 1"]));

        let wait_payload = build_swarm_action_payload(
            "swarm.wait",
            &json!({ "sinceSeq": 12, "mentionsOnly": false }),
            Some("swm_1"),
            Some("worker-1"),
        )
        .unwrap();
        assert_eq!(
            wait_payload,
            json!({
                "kind": "wait",
                "swarmId": "swm_1",
                "member": "worker-1",
                "sinceSeq": 12,
                "mentionsOnly": false,
            })
        );

        let read_seqs = build_swarm_action_payload(
            "swarm.read",
            &json!({ "seqs": [3, 9], "status": true }),
            Some("swm_1"),
            None,
        )
        .unwrap();
        assert_eq!(
            read_seqs,
            json!({ "kind": "read", "swarmId": "swm_1", "seqs": [3, 9], "status": true })
        );

        let hint = build_swarm_action_payload(
            "swarm.blackboard_hint",
            &json!({ "content": "Check auth" }),
            Some("swm_1"),
            Some("user"),
        )
        .unwrap();
        assert_eq!(
            hint,
            json!({ "kind": "blackboard_hint", "swarmId": "swm_1", "content": "Check auth", "creator": "user" })
        );
    }

    #[test]
    fn swarm_payloads_reject_invalid_inputs() {
        assert!(
            build_swarm_action_payload(
                "swarm.add",
                &json!({ "name": "w", "brief": "b", "workspace": "bogus" }),
                Some("swm_1"),
                None,
            )
            .is_err()
        );
        assert!(
            build_swarm_action_payload(
                "swarm.add",
                &json!({ "name": "w", "brief": "b", "n": 0 }),
                Some("swm_1"),
                None,
            )
            .is_err()
        );
        assert!(
            build_swarm_action_payload(
                "swarm.channel",
                &json!({ "op": "invalid" }),
                Some("swm_1"),
                None,
            )
            .is_err()
        );
        assert!(
            build_swarm_action_payload("swarm.overview_set", &json!({}), Some("swm_1"), None)
                .is_err()
        );
        assert!(ensure_swarm_action_ok(json!({ "ok": true })).is_ok());
        let err = ensure_swarm_action_ok(json!({
            "ok": false,
            "error": "worker not found"
        }))
        .unwrap_err();
        assert!(err.to_string().contains("worker not found"));
        assert_eq!(
            timeout_for("swarm.create", &json!({})),
            Duration::from_secs(300)
        );
        assert_eq!(
            timeout_for("swarm.add", &json!({})),
            Duration::from_secs(300)
        );
    }

    #[tokio::test]
    async fn swarm_http_routes_dispatch_and_check_ok() {
        let recorded = Arc::new(Mutex::new(Vec::<Value>::new()));
        let recorded_post = recorded.clone();
        let router = Router::new()
            .route(
                "/v1/swarms",
                get(|| async { Json(json!({ "swarms": [{ "id": "swm_1", "title": "Test" }] })) })
                    .post(move |Json(body): Json<Value>| {
                        let recorded_post = recorded_post.clone();
                        async move {
                            recorded_post.lock().unwrap().push(body.clone());
                            if body.get("kind").and_then(Value::as_str) == Some("delete") {
                                Json(json!({ "ok": false, "error": "cannot delete" }))
                            } else {
                                Json(json!({ "ok": true, "swarm": { "id": "swm_1" } }))
                            }
                        }
                    }),
            )
            .route(
                "/v1/swarms/{id}",
                get(|Query(query): Query<HashMap<String, String>>| async move {
                    Json(json!({
                        "swarm": {
                            "swarm": { "id": "swm_1" },
                            "sinceSeq": query.get("sinceSeq").cloned()
                        }
                    }))
                }),
            );

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let client = ControlClient {
            base_url: format!("http://{}", listener.local_addr().unwrap()),
            token: "test".into(),
            timeout: Duration::from_secs(2),
        };
        let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });

        let listed: Value = client.get("/v1/swarms").await.unwrap();
        assert_eq!(listed["swarms"][0]["id"], "swm_1");

        let get_path = build_swarm_get_path(&json!({ "sinceSeq": 7 }), Some("swm_1")).unwrap();
        let detail: Value = client.get(&get_path).await.unwrap();
        assert_eq!(detail["swarm"]["sinceSeq"], "7");

        let post_payload = build_swarm_action_payload(
            "swarm.post",
            &json!({ "text": "hello swarm" }),
            Some("swm_1"),
            Some("daemon-cli"),
        )
        .unwrap();
        let res =
            ensure_swarm_action_ok(client.post("/v1/swarms", post_payload).await.unwrap()).unwrap();
        assert_eq!(res["ok"], true);

        let del_payload =
            build_swarm_action_payload("swarm.delete", &json!({}), Some("swm_1"), None).unwrap();
        let del_res = client.post("/v1/swarms", del_payload).await.unwrap();
        assert!(ensure_swarm_action_ok(del_res).is_err());

        let calls = recorded.lock().unwrap();
        assert_eq!(calls.len(), 2);
        assert_eq!(calls[0]["kind"], "post");
        assert_eq!(calls[0]["author"], "daemon-cli");
        assert_eq!(calls[1]["kind"], "delete");
        server.abort();
    }
}
