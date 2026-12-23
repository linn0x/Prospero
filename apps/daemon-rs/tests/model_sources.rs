#![cfg(unix)]

use std::os::unix::fs::PermissionsExt;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use axum::body::Body;
use axum::extract::State;
use axum::http::{Request, StatusCode};
use axum::response::IntoResponse;
use axum::routing::get;
use prosperod_rs::{auth::Token, server::Api, worker::Database};
use serde_json::{Value, json};
use tempfile::TempDir;
use tower::ServiceExt;

static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
const SECRET: &str = "sk-prospero-source-secret-0123456789";
const BEARER: &str = "Bearer 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

fn write_cli(directory: &std::path::Path) -> std::path::PathBuf {
    let script = r#"#!/usr/bin/env python3
import json, sys
if sys.argv[1:] == ["--version"]:
    print("1.2.3-fake")
    sys.exit(0)
if sys.argv[1:] == ["auth", "status", "--json"]:
    sys.exit(0)
timeout = True
"#;
    let cli = directory.join("fake-claude-source.py");
    std::fs::write(&cli, script).unwrap();
    std::fs::set_permissions(&cli, std::fs::Permissions::from_mode(0o755)).unwrap();
    cli
}

#[derive(Clone)]
struct CatalogState {
    hits: Arc<AtomicUsize>,
    auth: Arc<Mutex<Vec<String>>>,
    body: Arc<Mutex<Value>>,
}

async fn models(
    State(state): State<CatalogState>,
    headers: axum::http::HeaderMap,
) -> axum::response::Response {
    state.hits.fetch_add(1, Ordering::SeqCst);
    let scheme = if headers.get("authorization").and_then(|v| v.to_str().ok())
        == Some(format!("Bearer {SECRET}").as_str())
    {
        "bearer"
    } else if headers.get("x-api-key").and_then(|v| v.to_str().ok()) == Some(SECRET) {
        "anthropic"
    } else {
        "missing"
    };
    state.auth.lock().unwrap().push(scheme.into());
    (
        StatusCode::OK,
        [("content-type", "application/json")],
        state.body.lock().unwrap().to_string(),
    )
        .into_response()
}

struct FakeServer {
    base_url: String,
    hits: Arc<AtomicUsize>,
    auth: Arc<Mutex<Vec<String>>>,
}

fn spawn_server() -> FakeServer {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let port = listener.local_addr().unwrap().port();
    let state = CatalogState {
        hits: Arc::new(AtomicUsize::new(0)),
        auth: Arc::new(Mutex::new(vec![])),
        body: Arc::new(Mutex::new(
            json!({"data":[{"id":"claude-test","display_name":"Claude Test","capabilities":{"tools":true}}]}),
        )),
    };
    let hits = state.hits.clone();
    let auth = state.auth.clone();
    let app = axum::Router::new()
        .route("/v1/models", get(models))
        .with_state(state);
    tokio::spawn(async move {
        let listener = tokio::net::TcpListener::from_std(listener).unwrap();
        axum::serve(listener, app).await.unwrap();
    });
    FakeServer {
        base_url: format!("http://127.0.0.1:{port}"),
        hits,
        auth,
    }
}

struct Harness {
    directory: TempDir,
    app: axum::Router,
}

impl Harness {
    async fn new() -> Self {
        let directory = TempDir::new().unwrap();
        let cli = write_cli(directory.path());
        unsafe {
            std::env::set_var("PROSPERO_CLAUDE_BIN", &cli);
        }
        let database = Database::open(directory.path().join("daemon"))
            .await
            .unwrap();
        let api = Api::new(
            database,
            Token::parse("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef".into())
                .unwrap(),
        );
        Self {
            directory,
            app: api.router(),
        }
    }

    async fn post(&self, payload: Value) -> (StatusCode, Value) {
        self.post_path("/v1/model-sources", payload).await
    }

    async fn post_path(&self, path: &str, payload: Value) -> (StatusCode, Value) {
        let response = self
            .app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri(path)
                    .header("authorization", BEARER)
                    .header("content-type", "application/json")
                    .body(Body::from(payload.to_string()))
                    .unwrap(),
            )
            .await
            .unwrap();
        let status = response.status();
        let bytes = axum::body::to_bytes(response.into_body(), 4 * 1024 * 1024)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }
}

impl Drop for Harness {
    fn drop(&mut self) {
        unsafe {
            std::env::remove_var("PROSPERO_CLAUDE_BIN");
        }
    }
}

fn envelope(action: Value) -> Value {
    json!({"type":"model.source.action","requestId":"req","action":action})
}

#[tokio::test]
async fn source_create_list_models_bind_and_delete_flow() {
    let _guard = SERIAL.lock().await;
    let harness = Harness::new().await;
    let server = spawn_server();

    let (status, result) = harness.post(envelope(json!({
        "kind":"create",
        "operationId":"op-create",
        "name":" Shared Claude ",
        "endpoints":[{"protocol":"anthropic","baseUrl":server.base_url}],
        "credential":{"name":"Main Key","apiKey":SECRET},
        "routes":[{"name":"Claude Test","model":"claude-test","protocol":"anthropic","enabled":true,"modelCapabilities":{"tools":true,"reasoning":true,"supportedEfforts":["low"]},"defaultEffort":"low"}]
    }))).await;
    assert_eq!(status, StatusCode::OK, "{result}");
    assert!(result.to_string().contains("Shared Claude"));
    assert!(!result.to_string().contains(SECRET));
    let source = &result["sources"][0];
    let source_id = source["id"].as_str().unwrap();
    let route_id = source["routes"][0]["id"].as_str().unwrap();
    let credential_id = source["credentials"][0]["id"].as_str().unwrap();
    let revision = source["revision"].as_i64().unwrap();

    let registry = harness
        .directory
        .path()
        .join("daemon/model-sources/.registry.json");
    assert_eq!(
        std::fs::metadata(registry).unwrap().permissions().mode() & 0o777,
        0o600
    );

    let (status, listed) = harness.post(envelope(json!({"kind":"list"}))).await;
    assert_eq!(status, StatusCode::OK, "{listed}");
    assert_eq!(listed["sources"].as_array().unwrap().len(), 1);

    let (status, catalog) = harness.post(envelope(json!({"kind":"models","sourceId":source_id,"revision":revision,"protocol":"anthropic","credentialId":credential_id}))).await;
    assert_eq!(status, StatusCode::OK, "{catalog}");
    assert_eq!(catalog["models"][0]["id"], "claude-test");
    assert_eq!(server.hits.load(Ordering::SeqCst), 1);
    assert_eq!(*server.auth.lock().unwrap(), vec!["anthropic"]);

    let (status, bound) = harness
        .post(envelope(
            json!({"kind":"bind","sourceId":source_id,"routeId":route_id,"revision":revision}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{bound}");
    let account_id = bound["accountId"].as_str().unwrap();
    let account = bound["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == account_id)
        .unwrap();
    assert_eq!(account["apiProfile"]["model"], "claude-test");
    assert_eq!(account["modelSource"]["sourceId"], source_id);
    assert_eq!(account["modelSource"]["routeId"], route_id);
    assert_eq!(account["modelSource"]["legacy"], false);
    // An API connection never replaces the subscription as the default.
    assert_eq!(account["isDefault"], false);

    let (status, blocked) = harness
        .post(envelope(
            json!({"kind":"delete","sourceId":source_id,"revision":revision}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{blocked}");
    assert_eq!(blocked["type"], "model.source.result");
    assert_eq!(blocked["ok"], false);
    assert_eq!(blocked["error"]["code"], "in_use");
    assert_eq!(blocked["error"]["message"], "模型源仍被账号或会话使用");
}

#[tokio::test]
async fn source_supports_openai_compatible_routes() {
    let _guard = SERIAL.lock().await;
    let harness = Harness::new().await;
    let server = spawn_server();

    let (status, result) = harness
        .post(envelope(json!({
            "kind":"create",
            "operationId":"op-openai-create",
            "name":"Shared OpenAI",
            "endpoints":[
                {"protocol":"openai_responses","baseUrl":format!("{}/responses", server.base_url)},
                {"protocol":"openai_chat_completions","baseUrl":format!("{}/chat/completions", server.base_url)}
            ],
            "credential":{"name":"OpenAI Key","apiKey":SECRET},
            "routes":[{"name":"GPT Test","model":"gpt-test","protocol":"openai_responses","enabled":true,"modelCapabilities":{"tools":true,"reasoning":false}}]
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{result}");
    let source = &result["sources"][0];
    assert_eq!(source["endpoints"][0]["baseUrl"], server.base_url);
    assert_eq!(source["routes"][0]["protocol"], "openai_responses");
    let source_id = source["id"].as_str().unwrap();
    let route_id = source["routes"][0]["id"].as_str().unwrap();
    let revision = source["revision"].as_i64().unwrap();

    for protocol in ["openai_responses", "openai_chat_completions"] {
        let (status, catalog) = harness
            .post(envelope(json!({
                "kind":"models", "sourceId":source_id, "revision":revision,
                "protocol":protocol, "credentialId":source["credentials"][0]["id"]
            })))
            .await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(catalog["ok"], true, "{catalog}");
    }
    assert_eq!(*server.auth.lock().unwrap(), vec!["bearer", "bearer"]);

    let (status, bound) = harness
        .post(envelope(
            json!({"kind":"bind","sourceId":source_id,"routeId":route_id,"revision":revision}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{bound}");
    let account_id = bound["accountId"].as_str().unwrap();
    let account = bound["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == account_id)
        .unwrap();
    assert_eq!(account["agent"], "codex");
    assert_eq!(account["engine"], "codex");
    assert_eq!(account["apiProfile"]["provider"], "openai_compatible");
    assert_eq!(account["apiProfile"]["protocol"], "openai_responses");
    assert_eq!(account["apiProfile"]["baseUrl"], server.base_url);
}

#[tokio::test]
async fn source_bind_accepts_explicit_runtime_agent() {
    let _guard = SERIAL.lock().await;
    let harness = Harness::new().await;
    let server = spawn_server();

    let (status, result) = harness
        .post(envelope(json!({
            "kind":"create",
            "operationId":"op-chat-create",
            "name":"Shared Chat",
            "endpoints":[{"protocol":"openai_chat_completions","baseUrl":format!("{}/chat/completions", server.base_url)}],
            "credential":{"name":"OpenAI Key","apiKey":SECRET},
            "routes":[{"name":"Chat Test","model":"chat-test","protocol":"openai_chat_completions","enabled":true,"modelCapabilities":{"tools":true,"contextWindow":32000,"maxOutputTokens":2048}}]
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{result}");
    let source = &result["sources"][0];
    let source_id = source["id"].as_str().unwrap();
    let route_id = source["routes"][0]["id"].as_str().unwrap();
    let revision = source["revision"].as_i64().unwrap();

    let (status, first) = harness
        .post(envelope(
            json!({"kind":"bind","sourceId":source_id,"routeId":route_id,"revision":revision}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{first}");
    let codex_id = first["accountId"].as_str().unwrap().to_owned();
    let codex = first["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == codex_id)
        .unwrap();
    assert_eq!(codex["agent"], "codex");
    assert_eq!(codex["engine"], "opencode");

    let (status, reused) = harness
        .post(envelope(
            json!({"kind":"bind","sourceId":source_id,"routeId":route_id,"revision":revision,"agent":"codex"}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{reused}");
    assert_eq!(reused["accountId"], codex_id);

    let (status, opencode) = harness
        .post(envelope(
            json!({"kind":"bind","sourceId":source_id,"routeId":route_id,"revision":revision,"agent":"opencode"}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{opencode}");
    let opencode_id = opencode["accountId"].as_str().unwrap().to_owned();
    assert_ne!(opencode_id, codex_id);
    let opencode_account = opencode["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == opencode_id)
        .unwrap();
    assert_eq!(opencode_account["agent"], "opencode");
    assert_eq!(opencode_account["engine"], "opencode");

    let (status, pi) = harness
        .post(envelope(
            json!({"kind":"bind","sourceId":source_id,"routeId":route_id,"revision":revision,"agent":"pi"}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{pi}");
    let pi_id = pi["accountId"].as_str().unwrap().to_owned();
    assert_ne!(pi_id, codex_id);
    assert_ne!(pi_id, opencode_id);
    let pi_account = pi["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == pi_id)
        .unwrap();
    assert_eq!(pi_account["agent"], "pi");
    assert_eq!(pi_account["engine"], "pi");

    let (status, invalid) = harness
        .post(envelope(
            json!({"kind":"bind","sourceId":source_id,"routeId":route_id,"revision":revision,"agent":"claude"}),
        ))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{invalid}");
    assert_eq!(invalid["code"], "invalid_request");
}

fn account_envelope(request_id: &str, extra: Value) -> Value {
    let mut value = extra.as_object().unwrap().clone();
    value.insert("requestId".into(), Value::String(request_id.into()));
    Value::Object(value)
}

async fn create_api_profile(
    harness: &Harness,
    request_id: &str,
    name: &str,
    base_url: &str,
    model: &str,
    key: &str,
) -> String {
    let (status, result) = harness
        .post_path(
            "/v1/accounts",
            account_envelope(
                request_id,
                json!({
                    "type":"agent.account.api.create",
                    "agent":"claude",
                    "name":name,
                    "provider":"anthropic_compatible",
                    "protocol":"anthropic",
                    "baseUrl":base_url,
                    "model":model,
                    "apiKey":key,
                    "modelCapabilities":{"tools":true}
                }),
            ),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{result}");
    result["accountId"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn migration_preview_apply_and_rollback_profiles() {
    let _guard = SERIAL.lock().await;
    let harness = Harness::new().await;
    let server = spawn_server();
    let first =
        create_api_profile(&harness, "a1", "One", &server.base_url, "claude-a", SECRET).await;
    let second_key = "sk-second-source-secret-0123456789";
    let second = create_api_profile(
        &harness,
        "a2",
        "Two",
        &server.base_url,
        "claude-b",
        second_key,
    )
    .await;

    let (status, preview) = harness
        .post(envelope(json!({"kind":"migration.preview"})))
        .await;
    assert_eq!(status, StatusCode::OK, "{preview}");
    let migrations = preview["migrations"].as_array().unwrap();
    assert_eq!(migrations.len(), 1, "{preview}");
    assert_eq!(migrations[0]["credentialCount"], 2);
    assert_eq!(migrations[0]["accounts"].as_array().unwrap().len(), 2);
    let migration_id = migrations[0]["id"].as_str().unwrap();

    let (status, applied) = harness
        .post(envelope(
            json!({"kind":"migration.apply","migrationId":migration_id,"name":"Migrated"}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{applied}");
    assert_eq!(applied["sources"].as_array().unwrap().len(), 1);
    let routes = applied["sources"][0]["routes"].as_array().unwrap();
    assert_eq!(routes.len(), 2);
    let accounts = applied["accounts"].as_array().unwrap();
    for id in [&first, &second] {
        let account = accounts.iter().find(|row| row["id"] == *id).unwrap();
        assert_eq!(account["modelSource"]["legacy"], true);
        assert_eq!(account["modelSource"]["sourceName"], "Migrated");
    }

    let (status, second_preview) = harness
        .post(envelope(json!({"kind":"migration.preview"})))
        .await;
    assert_eq!(status, StatusCode::OK, "{second_preview}");
    assert_eq!(second_preview["migrations"].as_array().unwrap().len(), 0);

    let (status, rollback) = harness
        .post(envelope(
            json!({"kind":"migration.rollback","accountIds":[first, second]}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{rollback}");
    assert!(
        rollback["accounts"]
            .as_array()
            .unwrap()
            .iter()
            .all(|row| row.get("modelSource").is_none())
    );
}

#[tokio::test]
async fn migration_apply_rejects_active_profile_sessions() {
    let _guard = SERIAL.lock().await;
    let harness = Harness::new().await;
    let workspace = TempDir::new().unwrap();
    let server = spawn_server();
    let account_id = create_api_profile(
        &harness,
        "active",
        "Active",
        &server.base_url,
        "claude-active",
        SECRET,
    )
    .await;
    let response = harness
        .app
        .clone()
        .oneshot(
            Request::builder()
                .method("POST")
                .uri("/v1/agent-sessions")
                .header("authorization", BEARER)
                .header("content-type", "application/json")
                .body(Body::from(
                    json!({
                        "title":"Active",
                        "workspace":workspace.path().to_str().unwrap(),
                        "autoApprove":false,
                        "accountId":account_id
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);

    let (status, preview) = harness
        .post(envelope(json!({"kind":"migration.preview"})))
        .await;
    assert_eq!(status, StatusCode::OK, "{preview}");
    let migration_id = preview["migrations"][0]["id"].as_str().unwrap();
    let (status, applied) = harness
        .post(envelope(
            json!({"kind":"migration.apply","migrationId":migration_id,"name":"Blocked"}),
        ))
        .await;
    assert_eq!(status, StatusCode::OK, "{applied}");
    assert_eq!(applied["type"], "model.source.result");
    assert_eq!(applied["ok"], false);
    assert_eq!(applied["error"]["code"], "in_use");
}

#[tokio::test]
async fn source_enriches_glm_routes_with_published_effort_levels() {
    let _guard = SERIAL.lock().await;
    let harness = Harness::new().await;
    let server = spawn_server();

    let (status, created) = harness
        .post(envelope(json!({
            "kind":"create",
            "operationId":"op-glm-create",
            "name":"GLM",
            "endpoints":[
                {"protocol":"openai_responses","baseUrl":format!("{}/responses", server.base_url)},
                {"protocol":"anthropic","baseUrl":server.base_url}
            ],
            "credential":{"name":"GLM Key","apiKey":SECRET},
            "routes":[
                {"name":"glm-5.3","model":"glm-5.3","protocol":"openai_responses","enabled":true,"defaultEffort":"high"},
                {"name":"glm-5.3-flash · Claude","model":"glm-5.3-flash","protocol":"anthropic","enabled":true,"modelCapabilities":{"tools":true,"reasoning":true}}
            ]
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{created}");
    let source = &created["sources"][0];
    let source_id = source["id"].as_str().unwrap();
    let revision = source["revision"].as_i64().unwrap();
    let routes = source["routes"].as_array().unwrap();
    for route in routes {
        assert_eq!(
            route["modelCapabilities"]["supportedEfforts"],
            json!(["low", "medium", "high", "max"]),
            "{route}"
        );
        assert_eq!(route["modelCapabilities"]["reasoning"], true, "{route}");
    }
    assert_eq!(routes[0]["modelCapabilities"]["contextWindow"], 1_048_576);
    assert_eq!(routes[0]["defaultEffort"], "high");

    let (status, bound) = harness
        .post(envelope(json!({
            "kind":"bind",
            "sourceId":source_id,
            "routeId":routes[0]["id"],
            "revision":revision
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{bound}");
    let account_id = bound["accountId"].as_str().unwrap();
    let account = bound["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == account_id)
        .unwrap();
    assert_eq!(
        account["apiProfile"]["modelCapabilities"]["supportedEfforts"],
        json!(["low", "medium", "high", "max"])
    );
    assert_eq!(
        account["apiProfile"]["modelCapabilities"]["contextWindow"],
        1_048_576
    );
}

#[tokio::test]
async fn source_binds_agy_for_openai_chat_completions_only() {
    let _guard = SERIAL.lock().await;
    let harness = Harness::new().await;
    let server = spawn_server();

    let (status, created) = harness
        .post(envelope(json!({
            "kind":"create",
            "operationId":"op-agy-source-create",
            "name":"OpenAI Gateway",
            "endpoints":[
                {"protocol":"openai_responses","baseUrl":format!("{}/responses", server.base_url)},
                {"protocol":"openai_chat_completions","baseUrl":format!("{}/v1", server.base_url)}
            ],
            "credential":{"name":"Gateway Key","apiKey":SECRET},
            "routes":[
                {"name":"deepseek-chat","model":"deepseek-chat","protocol":"openai_chat_completions","enabled":true},
                {"name":"gpt-5-responses","model":"gpt-5","protocol":"openai_responses","enabled":true}
            ]
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{created}");
    let source = &created["sources"][0];
    let source_id = source["id"].as_str().unwrap();
    let revision = source["revision"].as_i64().unwrap();
    let routes = source["routes"].as_array().unwrap();

    let (status, bound) = harness
        .post(envelope(json!({
            "kind":"bind",
            "sourceId":source_id,
            "routeId":routes[0]["id"],
            "revision":revision,
            "agent":"agy"
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{bound}");
    assert_eq!(bound["ok"], true, "{bound}");
    let account_id = bound["accountId"].as_str().unwrap();
    let account = bound["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == account_id)
        .unwrap();
    assert_eq!(account["agent"], "agy");
    assert_eq!(account["engine"], "agy");
    assert_eq!(account["apiProfile"]["model"], "deepseek-chat");
    assert_eq!(account["capabilities"]["plan"], false);

    // Non-chat-completions route cannot be bound to agy.
    let (status, rejected) = harness
        .post(envelope(json!({
            "kind":"bind",
            "sourceId":source_id,
            "routeId":routes[1]["id"],
            "revision":revision,
            "agent":"agy"
        })))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{rejected}");
}

#[tokio::test]
async fn source_supports_binding_multiple_credentials_on_single_route() {
    let _guard = SERIAL.lock().await;
    let harness = Harness::new().await;
    let server = spawn_server();

    let (status, created) = harness
        .post(envelope(json!({
            "kind":"create",
            "operationId":"op-multi-cred-create",
            "name":"GLM Gateway",
            "endpoints":[{"protocol":"anthropic","baseUrl":server.base_url}],
            "credential":{"name":"Account A","apiKey":"sk-glm-account-a-0123456789"},
            "routes":[{"name":"GLM 5.4","model":"glm-5.4","protocol":"anthropic","enabled":true}]
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{created}");
    let source = &created["sources"][0];
    let source_id = source["id"].as_str().unwrap().to_owned();
    let cred_a_id = source["credentials"][0]["id"].as_str().unwrap().to_owned();
    let route_id = source["routes"][0]["id"].as_str().unwrap().to_owned();
    let revision = source["revision"].as_i64().unwrap();

    // Add a second credential to the same GLM source (only 1 route needed).
    let (status, added_cred) = harness
        .post(envelope(json!({
            "kind":"credential.set",
            "sourceId":source_id,
            "revision":revision,
            "name":"Account B",
            "apiKey":"sk-glm-account-b-0123456789"
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{added_cred}");
    let updated_source = added_cred["sources"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == source_id)
        .unwrap();
    let revision_2 = updated_source["revision"].as_i64().unwrap();
    let cred_b_id = updated_source["credentials"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["name"] == "Account B")
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();

    // Bind default credential (omitted) and explicit Account B credential.
    let (status, bind_a) = harness
        .post(envelope(json!({
            "kind":"bind",
            "sourceId":source_id,
            "routeId":route_id,
            "revision":revision_2,
            "agent":"claude"
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{bind_a}");
    let acct_a = bind_a["accountId"].as_str().unwrap().to_owned();

    let (status, bind_b) = harness
        .post(envelope(json!({
            "kind":"bind",
            "sourceId":source_id,
            "routeId":route_id,
            "revision":revision_2,
            "credentialId":cred_b_id,
            "agent":"claude"
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{bind_b}");
    let acct_b = bind_b["accountId"].as_str().unwrap().to_owned();
    assert_ne!(acct_a, acct_b);

    let accounts = bind_b["accounts"].as_array().unwrap();
    let row_a = accounts.iter().find(|row| row["id"] == acct_a).unwrap();
    let row_b = accounts.iter().find(|row| row["id"] == acct_b).unwrap();
    assert_eq!(row_a["name"], "GLM Gateway / GLM 5.4");
    assert_eq!(row_a["modelSource"]["credentialId"], cred_a_id);
    assert_eq!(row_a["modelSource"]["credentialName"], "Account A");
    assert_eq!(row_a["modelSource"]["multiCredential"], true);
    assert_eq!(row_b["name"], "GLM Gateway / GLM 5.4 (Account B)");
    assert_eq!(row_b["modelSource"]["credentialId"], cred_b_id);
    assert_eq!(row_b["modelSource"]["credentialName"], "Account B");
    assert_eq!(row_b["modelSource"]["multiCredential"], true);

    // Updating source metadata preserves each binding's distinct credential & account name.
    let (status, renamed) = harness
        .post(envelope(json!({
            "kind":"update",
            "sourceId":source_id,
            "revision":revision_2,
            "name":"GLM Coding"
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{renamed}");
    let revision_3 = renamed["sources"][0]["revision"].as_i64().unwrap();
    let (status, rebind_b) = harness
        .post(envelope(json!({
            "kind":"bind",
            "sourceId":source_id,
            "routeId":route_id,
            "revision":revision_3,
            "credentialId":cred_b_id,
            "agent":"claude"
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{rebind_b}");
    assert_eq!(rebind_b["accountId"], acct_b);
    let row_b_after = rebind_b["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == acct_b)
        .unwrap();
    assert_eq!(row_b_after["name"], "GLM Coding / GLM 5.4 (Account B)");
    assert_eq!(row_b_after["modelSource"]["credentialId"], cred_b_id);

    // Credential from another source cannot be used here.
    let (status, other) = harness
        .post(envelope(json!({
            "kind":"create",
            "operationId":"op-other-src-cred",
            "name":"Other Source",
            "endpoints":[{"protocol":"anthropic","baseUrl":server.base_url}],
            "credential":{"name":"Foreign Key","apiKey":"sk-foreign-0123456789"},
            "routes":[{"name":"Other","model":"other-model","protocol":"anthropic","enabled":true}]
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{other}");
    let foreign_cred_id = other["sources"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["name"] == "Other Source")
        .unwrap()["credentials"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let (status, foreign_bind) = harness
        .post(envelope(json!({
            "kind":"bind",
            "sourceId":source_id,
            "routeId":route_id,
            "revision":revision_3,
            "credentialId":foreign_cred_id,
            "agent":"claude"
        })))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{foreign_bind}");

    // Removing the non-default Account B credential succeeds while retaining the pinned historical secret.
    let (status, removed) = harness
        .post(envelope(json!({
            "kind":"credential.remove",
            "sourceId":source_id,
            "revision":revision_3,
            "credentialId":cred_b_id
        })))
        .await;
    assert_eq!(status, StatusCode::OK, "{removed}");
    assert_eq!(removed["ok"], true, "{removed}");
    let (status, listed_after) = harness.post(envelope(json!({"kind":"list"}))).await;
    assert_eq!(status, StatusCode::OK, "{listed_after}");
    let registry_json: Value = serde_json::from_str(
        &std::fs::read_to_string(
            harness
                .directory
                .path()
                .join("daemon/model-sources/.registry.json"),
        )
        .unwrap(),
    )
    .unwrap();
    assert!(
        registry_json["credentials"]
            .as_array()
            .unwrap()
            .iter()
            .any(|row| {
                row["id"] == cred_b_id && row["secret"] == "sk-glm-account-b-0123456789"
            })
    );
}
