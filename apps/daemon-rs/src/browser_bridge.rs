use std::fs;
use std::io::{BufRead, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use reqwest::Client;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::error::{Error, Result};

const BRIDGE_FILE_NAME: &str = "browser-bridge.json";

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct BridgeFile {
    version: u32,
    base_url: String,
    token: String,
    pid: Option<u32>,
}

#[derive(Debug, Clone)]
pub struct BrowserBridgeClient {
    base_url: String,
    token: String,
    client: Client,
    handoff_client: Client,
}

impl BrowserBridgeClient {
    pub fn from_home(home: &Path) -> Result<Self> {
        let bridge = read_bridge_file(&home.join(BRIDGE_FILE_NAME))?;
        Ok(Self {
            base_url: bridge.base_url.trim_end_matches('/').to_owned(),
            token: bridge.token,
            client: http_client(Duration::from_secs(75))?,
            handoff_client: http_client(Duration::from_secs(330))?,
        })
    }

    pub async fn get_state(&self) -> Result<Value> {
        let response = self
            .client
            .get(format!("{}/v1/state", self.base_url))
            .bearer_auth(&self.token)
            .send()
            .await
            .map_err(|err| Error::Invalid(format!("无法连接内置浏览器: {err}")))?;
        parse_response(response).await
    }

    pub async fn action(
        &self,
        action: &str,
        params: Value,
        session_id: Option<&str>,
    ) -> Result<Value> {
        let client = if action == "handoff" {
            &self.handoff_client
        } else {
            &self.client
        };
        let mut body = serde_json::Map::new();
        body.insert("action".into(), json!(action));
        body.insert("params".into(), params);
        if let Some(session_id) = session_id {
            body.insert("sessionId".into(), json!(session_id));
        }
        let response = client
            .post(format!("{}/v1/action", self.base_url))
            .bearer_auth(&self.token)
            .json(&Value::Object(body))
            .send()
            .await
            .map_err(|err| Error::Invalid(format!("内置浏览器调用失败: {err}")))?;
        parse_response(response).await
    }
}

fn http_client(timeout: Duration) -> Result<Client> {
    Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(timeout)
        .build()
        .map_err(|err| Error::Invalid(err.to_string()))
}

async fn parse_response(response: reqwest::Response) -> Result<Value> {
    let status = response.status();
    let payload: Value = response
        .json()
        .await
        .map_err(|err| Error::Invalid(format!("内置浏览器响应格式无效: {err}")))?;
    if !status.is_success() || payload.get("ok") == Some(&Value::Bool(false)) {
        let msg = payload
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("内置浏览器操作失败");
        return Err(Error::Invalid(msg.to_owned()));
    }
    Ok(payload)
}

fn valid_loopback_url(url: &str) -> bool {
    let Ok(parsed) = reqwest::Url::parse(url) else {
        return false;
    };
    parsed.scheme() == "http" && parsed.host_str() == Some("127.0.0.1") && parsed.port().is_some()
}

fn read_bridge_file(path: &Path) -> Result<BridgeFile> {
    let raw = fs::read_to_string(path).map_err(|_| {
        Error::Invalid(format!(
            "Prospero Desktop 内置浏览器未运行（未找到 {}）。请先打开 Prospero 桌面端。",
            path.display()
        ))
    })?;
    let bridge: BridgeFile = serde_json::from_str(&raw)
        .map_err(|err| Error::Invalid(format!("browser-bridge.json 解析失败: {err}")))?;
    if bridge.version != 1
        || !valid_loopback_url(&bridge.base_url)
        || bridge.token.trim().is_empty()
    {
        return Err(Error::Invalid("browser-bridge.json 配置无效".into()));
    }
    if let Some(pid) = bridge.pid
        && !pid_alive(pid)
    {
        return Err(Error::Invalid(
            "Prospero Desktop 进程已退出，内置浏览器不可用".into(),
        ));
    }
    Ok(bridge)
}

#[cfg(unix)]
fn pid_alive(pid: u32) -> bool {
    if pid == 0 {
        return false;
    }
    let res = unsafe { libc::kill(pid as i32, 0) };
    if res == 0 {
        return true;
    }
    std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

#[cfg(not(unix))]
fn pid_alive(_pid: u32) -> bool {
    true
}

pub fn bridge_available(home: &Path) -> bool {
    read_bridge_file(&home.join(BRIDGE_FILE_NAME)).is_ok()
}

fn env_value<'a>(environment: &'a [(String, String)], key: &str) -> Option<&'a str> {
    environment
        .iter()
        .rev()
        .find(|(k, _)| k == key)
        .map(|(_, v)| v.as_str())
        .filter(|value| !value.trim().is_empty())
}

pub fn resolve_prospero_cli_path(environment: &[(String, String)]) -> Option<PathBuf> {
    let exe_name = if cfg!(windows) {
        "prospero.exe"
    } else {
        "prospero"
    };
    if let Ok(current) = std::env::current_exe()
        && let Some(dir) = current.parent()
    {
        let sibling = dir.join(exe_name);
        if sibling.is_file() {
            return Some(sibling);
        }
    }
    if let Some(path_var) = env_value(environment, "PATH") {
        for dir in std::env::split_paths(path_var) {
            let candidate = dir.join(exe_name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    None
}

fn resolve_home_from_env(environment: &[(String, String)]) -> Option<PathBuf> {
    env_value(environment, "PROSPERO_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("PROSPERO_HOME").map(PathBuf::from))
}

/// Returns Codex `-c` overrides to automatically register `prospero_browser` MCP
/// when Prospero Desktop's built-in browser bridge is active.
pub fn codex_browser_mcp_args(environment: &[(String, String)]) -> Vec<String> {
    let Some(home) = resolve_home_from_env(environment) else {
        return Vec::new();
    };
    if !bridge_available(&home) {
        return Vec::new();
    }
    let Some(cli) = resolve_prospero_cli_path(environment) else {
        return Vec::new();
    };
    let Ok(cmd_toml) = serde_json::to_string(&cli.to_string_lossy().into_owned()) else {
        return Vec::new();
    };
    let Ok(home_toml) = serde_json::to_string(&home.to_string_lossy().into_owned()) else {
        return Vec::new();
    };
    let mut args = vec![
        "-c".into(),
        format!("mcp_servers.prospero_browser.command={cmd_toml}"),
        "-c".into(),
        "mcp_servers.prospero_browser.args=[\"mcp\",\"browser\"]".into(),
        "-c".into(),
        format!("mcp_servers.prospero_browser.env.PROSPERO_HOME={home_toml}"),
    ];
    if let Some(session_id) = env_value(environment, "PROSPERO_SESSION_ID")
        && let Ok(sid_toml) = serde_json::to_string(session_id)
    {
        args.push("-c".into());
        args.push(format!(
            "mcp_servers.prospero_browser.env.PROSPERO_SESSION_ID={sid_toml}"
        ));
    }
    args
}

/// Returns JSON for `claude --mcp-config <json>` when Prospero Desktop's
/// built-in browser bridge is active.
pub fn claude_browser_mcp_config(environment: &[(String, String)]) -> Option<String> {
    let home = resolve_home_from_env(environment)?;
    if !bridge_available(&home) {
        return None;
    }
    let cli = resolve_prospero_cli_path(environment)?;
    let mut mcp_env = serde_json::Map::new();
    mcp_env.insert("PROSPERO_HOME".into(), json!(home.to_string_lossy()));
    if let Some(session_id) = env_value(environment, "PROSPERO_SESSION_ID") {
        mcp_env.insert("PROSPERO_SESSION_ID".into(), json!(session_id));
    }
    Some(
        json!({
            "mcpServers": {
                "prospero_browser": {
                    "command": cli.to_string_lossy(),
                    "args": ["mcp", "browser"],
                    "env": mcp_env
                }
            }
        })
        .to_string(),
    )
}

fn mcp_tools_schema() -> Value {
    json!([
        {
            "name": "browser_tabs",
            "description": "List open tabs and current state (activeTabId, devMode, console/network counts) in Prospero's built-in browser.",
            "inputSchema": { "type": "object", "properties": {} }
        },
        {
            "name": "browser_open",
            "description": "Navigate the built-in browser to an http(s) URL (opens or focuses the browser pane).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "url": { "type": "string", "description": "Target http:// or https:// URL (e.g. http://localhost:3000)" },
                    "tabId": { "type": "string" },
                    "newTab": { "type": "boolean" }
                },
                "required": ["url"]
            }
        },
        {
            "name": "browser_snapshot",
            "description": "Capture the accessibility tree of the current page with deterministic [ref=e1] element handles for clicking/typing.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "tabId": { "type": "string" },
                    "interactiveOnly": { "type": "boolean" },
                    "maxNodes": { "type": "integer" }
                }
            }
        },
        {
            "name": "browser_click",
            "description": "Click an element identified by ref (from browser_snapshot) or CSS selector.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ref": { "type": "string", "description": "Element ref from browser_snapshot, e.g. e3" },
                    "selector": { "type": "string", "description": "CSS selector fallback" },
                    "tabId": { "type": "string" }
                }
            }
        },
        {
            "name": "browser_type",
            "description": "Type text into an input/textarea identified by ref or CSS selector.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ref": { "type": "string" },
                    "selector": { "type": "string" },
                    "text": { "type": "string" },
                    "clear": { "type": "boolean" },
                    "submit": { "type": "boolean" },
                    "tabId": { "type": "string" }
                },
                "required": ["text"]
            }
        },
        {
            "name": "browser_press",
            "description": "Press a keyboard key or shortcut (e.g. Enter, Tab, Escape, Meta+a).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "key": { "type": "string" },
                    "tabId": { "type": "string" }
                },
                "required": ["key"]
            }
        },
        {
            "name": "browser_scroll",
            "description": "Scroll the current page by deltaX/deltaY pixels.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "deltaX": { "type": "number" },
                    "deltaY": { "type": "number" },
                    "tabId": { "type": "string" }
                }
            }
        },
        {
            "name": "browser_select",
            "description": "Select an option on a <select> element by value or visible label.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "ref": { "type": "string" },
                    "selector": { "type": "string" },
                    "value": { "type": "string" },
                    "tabId": { "type": "string" }
                },
                "required": ["value"]
            }
        },
        {
            "name": "browser_wait",
            "description": "Wait for text, CSS selector, URL substring, or a delay in milliseconds.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "text": { "type": "string" },
                    "selector": { "type": "string" },
                    "urlIncludes": { "type": "string" },
                    "ms": { "type": "integer" },
                    "timeoutMs": { "type": "integer" },
                    "tabId": { "type": "string" }
                }
            }
        },
        {
            "name": "browser_screenshot",
            "description": "Capture a PNG screenshot of the active page in the built-in browser.",
            "inputSchema": {
                "type": "object",
                "properties": { "tabId": { "type": "string" } }
            }
        },
        {
            "name": "browser_console",
            "description": "Read recent browser console messages and uncaught exceptions via CDP.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "tabId": { "type": "string" },
                    "level": { "type": "string", "enum": ["log", "info", "warn", "error", "debug"] },
                    "limit": { "type": "integer" }
                }
            }
        },
        {
            "name": "browser_network",
            "description": "Read recent network requests, HTTP statuses, and failed loads via CDP.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "tabId": { "type": "string" },
                    "errorsOnly": { "type": "boolean" },
                    "limit": { "type": "integer" }
                }
            }
        },
        {
            "name": "browser_eval",
            "description": "Evaluate JavaScript in the page via CDP Runtime.evaluate (requires Dev mode or user approval).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "expression": { "type": "string" },
                    "tabId": { "type": "string" }
                },
                "required": ["expression"]
            }
        },
        {
            "name": "browser_back",
            "description": "Navigate back in the current browser tab.",
            "inputSchema": { "type": "object", "properties": { "tabId": { "type": "string" } } }
        },
        {
            "name": "browser_reload",
            "description": "Reload the current browser tab.",
            "inputSchema": { "type": "object", "properties": { "tabId": { "type": "string" } } }
        },
        {
            "name": "browser_close_tab",
            "description": "Close a browser tab by tabId (or the active tab).",
            "inputSchema": { "type": "object", "properties": { "tabId": { "type": "string" } } }
        },
        {
            "name": "browser_request_human",
            "description": "Pause and ask the user to complete login/SSO/CAPTCHA in the built-in browser, then resume.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "reason": { "type": "string" },
                    "tabId": { "type": "string" }
                }
            }
        }
    ])
}

fn tool_to_action(name: &str) -> Option<&'static str> {
    match name {
        "browser_tabs" => Some("tabs"),
        "browser_open" => Some("open"),
        "browser_snapshot" => Some("snapshot"),
        "browser_click" => Some("click"),
        "browser_type" => Some("type"),
        "browser_press" => Some("press"),
        "browser_scroll" => Some("scroll"),
        "browser_select" => Some("select"),
        "browser_wait" => Some("wait"),
        "browser_screenshot" => Some("screenshot"),
        "browser_console" => Some("console"),
        "browser_network" => Some("network"),
        "browser_eval" => Some("eval"),
        "browser_back" => Some("back"),
        "browser_reload" => Some("reload"),
        "browser_close_tab" => Some("close_tab"),
        "browser_request_human" => Some("handoff"),
        _ => None,
    }
}

pub async fn handle_mcp_request_line(
    home: &Path,
    line: &str,
    session_id: Option<&str>,
) -> Option<Value> {
    let req: Value = serde_json::from_str(line).ok()?;
    let id = req.get("id").cloned();
    let method = req.get("method").and_then(Value::as_str).unwrap_or("");
    let params = req.get("params").cloned().unwrap_or_else(|| json!({}));

    // Notifications (no id) must not emit responses.
    let id = id?;

    let result = match method {
        "initialize" => Ok(json!({
            "protocolVersion": "2024-11-05",
            "capabilities": { "tools": {} },
            "serverInfo": {
                "name": "prospero-browser",
                "version": env!("CARGO_PKG_VERSION")
            }
        })),
        "ping" => Ok(json!({})),
        "tools/list" => Ok(json!({ "tools": mcp_tools_schema() })),
        "tools/call" => {
            let tool_name = params.get("name").and_then(Value::as_str).unwrap_or("");
            let args = params
                .get("arguments")
                .cloned()
                .unwrap_or_else(|| json!({}));
            match tool_to_action(tool_name) {
                None => Ok(json!({
                    "isError": true,
                    "content": [{ "type": "text", "text": format!("Unknown tool: {tool_name}") }]
                })),
                Some(action) => match BrowserBridgeClient::from_home(home) {
                    Err(err) => Ok(json!({
                        "isError": true,
                        "content": [{ "type": "text", "text": err.to_string() }]
                    })),
                    Ok(client) => match client.action(action, args, session_id).await {
                        Err(err) => Ok(json!({
                            "isError": true,
                            "content": [{ "type": "text", "text": err.to_string() }]
                        })),
                        Ok(mut payload) => {
                            if action == "screenshot"
                                && let Some(data_b64) = payload
                                    .get("dataBase64")
                                    .and_then(Value::as_str)
                                    .map(str::to_owned)
                            {
                                if let Some(obj) = payload.as_object_mut() {
                                    obj.remove("dataBase64");
                                }
                                Ok(json!({
                                    "content": [
                                        {
                                            "type": "image",
                                            "data": data_b64,
                                            "mimeType": "image/png"
                                        },
                                        {
                                            "type": "text",
                                            "text": serde_json::to_string_pretty(&payload).unwrap_or_default()
                                        }
                                    ]
                                }))
                            } else if action == "snapshot"
                                && let Some(snapshot_text) =
                                    payload.get("snapshot").and_then(Value::as_str)
                            {
                                let url = payload
                                    .get("tab")
                                    .and_then(|t| t.get("url"))
                                    .and_then(Value::as_str)
                                    .unwrap_or("");
                                let title = payload
                                    .get("tab")
                                    .and_then(|t| t.get("title"))
                                    .and_then(Value::as_str)
                                    .unwrap_or("");
                                Ok(json!({
                                    "content": [{
                                        "type": "text",
                                        "text": format!("URL: {url}\nTitle: {title}\n\n{snapshot_text}")
                                    }]
                                }))
                            } else {
                                Ok(json!({
                                    "content": [{
                                        "type": "text",
                                        "text": serde_json::to_string_pretty(&payload).unwrap_or_default()
                                    }]
                                }))
                            }
                        }
                    },
                },
            }
        }
        other => Err((-32601, format!("Method not found: {other}"))),
    };

    Some(match result {
        Ok(res) => json!({ "jsonrpc": "2.0", "id": id, "result": res }),
        Err((code, message)) => json!({
            "jsonrpc": "2.0",
            "id": id,
            "error": { "code": code, "message": message }
        }),
    })
}

pub async fn run_mcp_stdio(home: &Path, session_id: Option<&str>) -> Result<()> {
    let (line_tx, mut line_rx) = tokio::sync::mpsc::unbounded_channel::<String>();
    std::thread::spawn(move || {
        let stdin = std::io::stdin();
        for line in stdin.lock().lines().map_while(std::result::Result::ok) {
            if line_tx.send(line).is_err() {
                break;
            }
        }
    });

    let (reply_tx, mut reply_rx) = tokio::sync::mpsc::unbounded_channel::<Value>();
    let writer = tokio::spawn(async move {
        while let Some(reply) = reply_rx.recv().await {
            let encoded = serde_json::to_string(&reply).unwrap_or_default();
            let mut stdout = std::io::stdout().lock();
            if stdout.write_all(encoded.as_bytes()).is_err()
                || stdout.write_all(b"\n").is_err()
                || stdout.flush().is_err()
            {
                break;
            }
        }
    });

    let mut in_flight = tokio::task::JoinSet::new();
    while let Some(line) = line_rx.recv().await {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let method = serde_json::from_str::<Value>(trimmed)
            .ok()
            .and_then(|v| v.get("method").and_then(Value::as_str).map(str::to_owned))
            .unwrap_or_default();
        if method == "tools/call" {
            let home_owned = home.to_path_buf();
            let line_owned = trimmed.to_owned();
            let sid_owned = session_id.map(str::to_owned);
            let tx = reply_tx.clone();
            in_flight.spawn(async move {
                if let Some(reply) =
                    handle_mcp_request_line(&home_owned, &line_owned, sid_owned.as_deref()).await
                {
                    let _ = tx.send(reply);
                }
            });
        } else if let Some(reply) = handle_mcp_request_line(home, trimmed, session_id).await {
            let _ = reply_tx.send(reply);
        }
        while in_flight.try_join_next().is_some() {}
    }

    while in_flight.join_next().await.is_some() {}
    drop(reply_tx);
    let _ = writer.await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[test]
    fn codex_and_claude_injection_require_live_bridge_and_cli() {
        let temp = tempfile::tempdir().unwrap();
        let cli = temp.path().join(if cfg!(windows) {
            "prospero.exe"
        } else {
            "prospero"
        });
        fs::write(&cli, b"bin").unwrap();
        let env = vec![
            (
                "PROSPERO_HOME".into(),
                temp.path().to_string_lossy().into_owned(),
            ),
            ("PATH".into(), temp.path().to_string_lossy().into_owned()),
            ("PROSPERO_SESSION_ID".into(), "sess-42".into()),
        ];

        assert!(!bridge_available(temp.path()));
        assert!(codex_browser_mcp_args(&env).is_empty());
        assert!(claude_browser_mcp_config(&env).is_none());

        fs::write(
            temp.path().join(BRIDGE_FILE_NAME),
            json!({
                "version": 1,
                "baseUrl": "http://127.0.0.1:43210",
                "token": "abc123",
                "pid": std::process::id()
            })
            .to_string(),
        )
        .unwrap();

        assert!(bridge_available(temp.path()));
        let codex_args = codex_browser_mcp_args(&env);
        assert_eq!(codex_args.len(), 8);
        assert!(codex_args[1].starts_with("mcp_servers.prospero_browser.command="));
        assert_eq!(
            codex_args[3],
            "mcp_servers.prospero_browser.args=[\"mcp\",\"browser\"]"
        );
        assert!(codex_args[5].starts_with("mcp_servers.prospero_browser.env.PROSPERO_HOME="));
        assert_eq!(
            codex_args[7],
            "mcp_servers.prospero_browser.env.PROSPERO_SESSION_ID=\"sess-42\""
        );

        let claude_json = claude_browser_mcp_config(&env).unwrap();
        let parsed: Value = serde_json::from_str(&claude_json).unwrap();
        assert_eq!(
            parsed["mcpServers"]["prospero_browser"]["args"],
            json!(["mcp", "browser"])
        );
        assert_eq!(
            parsed["mcpServers"]["prospero_browser"]["env"]["PROSPERO_SESSION_ID"],
            json!("sess-42")
        );
    }

    #[tokio::test]
    async fn browser_bridge_client_handoff_tolerates_longer_wait_and_ping_does_not_block() {
        let client = BrowserBridgeClient {
            base_url: "http://127.0.0.1:1".into(),
            token: "tok".into(),
            client: http_client(Duration::from_secs(75)).unwrap(),
            handoff_client: http_client(Duration::from_secs(330)).unwrap(),
        };
        let err = client.action("handoff", json!({}), None).await.unwrap_err();
        assert!(err.to_string().contains("内置浏览器调用失败"));

        let temp = tempfile::tempdir().unwrap();
        let ping = handle_mcp_request_line(
            temp.path(),
            r#"{"jsonrpc":"2.0","id":9,"method":"ping"}"#,
            None,
        )
        .await
        .unwrap();
        assert_eq!(ping["id"], json!(9));
        assert_eq!(ping["result"], json!({}));
    }

    #[tokio::test]
    async fn mcp_stdio_handles_initialize_list_and_call() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut buf = [0u8; 4096];
            let _ = socket.read(&mut buf).await.unwrap();
            let body = r#"{"ok":true,"tab":{"id":"t1","url":"http://localhost:3000","title":"App"},"nodeCount":2,"snapshot":"- button [ref=e1] \"Save\""}"#;
            let reply = format!(
                "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            socket.write_all(reply.as_bytes()).await.unwrap();
        });

        let temp = tempfile::tempdir().unwrap();
        fs::write(
            temp.path().join(BRIDGE_FILE_NAME),
            json!({
                "version": 1,
                "baseUrl": format!("http://127.0.0.1:{}", addr.port()),
                "token": "secret-token",
                "pid": std::process::id()
            })
            .to_string(),
        )
        .unwrap();

        let init = handle_mcp_request_line(
            temp.path(),
            r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
            None,
        )
        .await
        .unwrap();
        assert_eq!(init["result"]["serverInfo"]["name"], "prospero-browser");

        let list = handle_mcp_request_line(
            temp.path(),
            r#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            None,
        )
        .await
        .unwrap();
        let tools = list["result"]["tools"].as_array().unwrap();
        assert!(tools.iter().any(|t| t["name"] == "browser_snapshot"));

        let call = handle_mcp_request_line(
            temp.path(),
            r#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"browser_snapshot","arguments":{}}}"#,
            Some("sess-1"),
        )
        .await
        .unwrap();
        let text = call["result"]["content"][0]["text"].as_str().unwrap();
        assert!(text.contains("http://localhost:3000"));
        assert!(text.contains("[ref=e1]"));
    }
}
