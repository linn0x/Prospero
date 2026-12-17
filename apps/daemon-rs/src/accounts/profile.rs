//! Third-party API profile validation and session environment.
//!
//! Third-party API profiles are non-secret metadata stored in SQLite; the API
//! Key lives in the account's mode-0600 credential file. This module mirrors
//! the legacy `cleanApiProfile`, `ApiHeadersSchema` and per-agent environment
//! rules for Claude/Anthropic and Codex/OpenAI-compatible profiles.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex, OnceLock};
use std::time::SystemTime;

use serde::{Deserialize, Serialize};
use ts_rs::TS;

use crate::error::{Error, Result};

const MAX_BASE_URL: usize = 2000;
const MAX_MODEL: usize = 300;
const MAX_HEADERS: usize = 32;
const MAX_HEADER_NAME: usize = 100;
const MAX_HEADER_VALUE: usize = 8192;

/// Header names the user can never override: authentication goes through the
/// API Key field, and transport headers are owned by the HTTP stack.
const BANNED_HEADERS: &[&str] = &[
    "authorization",
    "x-api-key",
    "host",
    "content-length",
    "transfer-encoding",
    "connection",
    "upgrade",
    "expect",
    "trailer",
    "te",
    "proxy-authorization",
    "proxy-connection",
];

/// Declared model capabilities. The gateway is trusted to report these; the
/// daemon only enforces local shape and session limits.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct ModelCapabilities {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number")]
    pub context_window: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number")]
    pub max_output_tokens: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tools: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub vision: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub supported_efforts: Option<Vec<String>>,
}

impl ModelCapabilities {
    pub(crate) fn clean(value: serde_json::Value) -> Result<Option<Self>> {
        if value.is_null() {
            return Ok(None);
        }
        let parsed: ModelCapabilities =
            serde_json::from_value(value).map_err(|_| Error::Invalid("模型能力配置无效".into()))?;
        let positive = |field: Option<i64>| -> Result<()> {
            if let Some(value) = field
                && !(1..=100_000_000).contains(&value)
            {
                return Err(Error::Invalid(
                    "模型能力配置无效：上下文和输出上限须为正整数".into(),
                ));
            }
            Ok(())
        };
        positive(parsed.context_window)?;
        positive(parsed.max_output_tokens)?;
        if let (Some(context), Some(output)) = (parsed.context_window, parsed.max_output_tokens)
            && output > context
        {
            return Err(Error::Invalid(
                "模型能力配置无效：输出不能超过上下文".into(),
            ));
        }
        if let Some(efforts) = &parsed.supported_efforts
            && (efforts.len() > 10
                || efforts
                    .iter()
                    .any(|level| !ALLOWED_EFFORTS.contains(&level.as_str())))
        {
            return Err(Error::Invalid("模型能力配置无效：推理强度不支持".into()));
        }
        // A model that explicitly cannot reason cannot declare effort levels.
        if parsed.reasoning == Some(false) && parsed.supported_efforts.is_some() {
            return Err(Error::Invalid(
                "模型能力配置无效：不支持推理时不能声明推理强度".into(),
            ));
        }
        Ok(Some(parsed))
    }
}

const ALLOWED_EFFORTS: &[&str] = &[
    "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra",
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
#[ts(rename_all = "snake_case")]
pub enum ModelCapabilitySupportValue {
    Enforced,
    Unsupported,
}

/// Reports only explicitly declared capabilities; enforcement is engine-specific.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct ModelCapabilitySupport {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub context_window: Option<ModelCapabilitySupportValue>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_output_tokens: Option<ModelCapabilitySupportValue>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tools: Option<ModelCapabilitySupportValue>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub vision: Option<ModelCapabilitySupportValue>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning: Option<ModelCapabilitySupportValue>,
}

pub(crate) fn capability_support(profile: &ApiProfile) -> Option<ModelCapabilitySupport> {
    let caps = profile.model_capabilities.as_ref()?;
    let lower_model = profile.model.to_lowercase();
    let protocol = profile.protocol();
    let claude_native_window = protocol == "anthropic"
        && ["claude-", "opus", "sonnet", "haiku", "fable", "[1m]"]
            .iter()
            .any(|needle| lower_model.contains(needle));
    Some(ModelCapabilitySupport {
        context_window: caps.context_window.map(|_| {
            if claude_native_window {
                ModelCapabilitySupportValue::Unsupported
            } else {
                ModelCapabilitySupportValue::Enforced
            }
        }),
        max_output_tokens: caps.max_output_tokens.map(|_| {
            if protocol == "anthropic" {
                ModelCapabilitySupportValue::Enforced
            } else {
                ModelCapabilitySupportValue::Unsupported
            }
        }),
        tools: caps.tools.map(|_| ModelCapabilitySupportValue::Enforced),
        vision: caps.vision.map(|vision| {
            if !vision || protocol == "anthropic" {
                ModelCapabilitySupportValue::Enforced
            } else {
                ModelCapabilitySupportValue::Unsupported
            }
        }),
        reasoning: caps.reasoning.map(|reasoning| {
            if (protocol == "anthropic" && reasoning)
                || (protocol == "openai_responses" && !reasoning)
            {
                ModelCapabilitySupportValue::Unsupported
            } else {
                ModelCapabilitySupportValue::Enforced
            }
        }),
    })
}

/// Public, non-secret API profile carried in account snapshots.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct ApiProfile {
    pub provider: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub protocol: Option<String>,
    pub base_url: String,
    pub model: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model_capabilities: Option<ModelCapabilities>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub headers: Option<BTreeMap<String, String>>,
}

impl ApiProfile {
    pub fn protocol(&self) -> &str {
        self.protocol.as_deref().unwrap_or("anthropic")
    }
}

pub(crate) fn agent_kind(profile: &ApiProfile) -> crate::protocol::AgentKind {
    match profile.protocol() {
        "anthropic" => crate::protocol::AgentKind::Claude,
        "openai_chat_completions" => crate::protocol::AgentKind::Opencode,
        _ => crate::protocol::AgentKind::Codex,
    }
}

/// Wire input uses a JSON object for headers; SQLite stores the same shape.
pub(crate) fn parse_profile_json(raw: &str) -> Option<ApiProfile> {
    serde_json::from_str::<ApiProfile>(raw).ok()
}

fn valid_header_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= MAX_HEADER_NAME
        && name
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"!#$%&'*+.^_`|~-".contains(&c))
}

/// Credentials in the form `scheme://value` supply their own authorization
/// scheme. The scheme is opaque here and does not select a provider or endpoint.
pub(crate) fn uses_raw_authorization(secret: &str) -> bool {
    let trimmed = secret.trim();
    let Some((scheme, rest)) = trimmed.split_once("://") else {
        return false;
    };
    !scheme.is_empty()
        && scheme
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.'))
        && !rest.is_empty()
        && !trimmed.chars().any(char::is_whitespace)
}

/// Formats an `Authorization` header value, preserving scheme-prefixed tokens
/// verbatim while prefixing plain API keys with `Bearer `.
pub(crate) fn format_authorization_header(secret: &str) -> String {
    let trimmed = secret.trim();
    if uses_raw_authorization(trimmed) {
        trimmed.to_owned()
    } else {
        format!("Bearer {trimmed}")
    }
}

pub(crate) fn clean_headers(
    value: Option<serde_json::Value>,
) -> Result<Option<BTreeMap<String, String>>> {
    let Some(value) = value else {
        return Ok(None);
    };
    let object = value
        .as_object()
        .ok_or_else(|| Error::Invalid("自定义 Header 无效".into()))?;
    if object.len() > MAX_HEADERS {
        return Err(Error::Invalid("最多配置 32 个 Header".into()));
    }
    let mut seen: HashSet<String> = HashSet::new();
    let mut headers = BTreeMap::new();
    for (name, raw_value) in object {
        if !valid_header_name(name) {
            return Err(Error::Invalid("Header 名称无效".into()));
        }
        let lower = name.to_ascii_lowercase();
        if BANNED_HEADERS.contains(&lower.as_str()) {
            return Err(Error::Invalid(
                "认证头请使用 API Key，不能覆盖传输头".into(),
            ));
        }
        if !seen.insert(lower) {
            return Err(Error::Invalid("Header 名称不能重复".into()));
        }
        let value = raw_value
            .as_str()
            .ok_or_else(|| Error::Invalid("Header 值无效".into()))?;
        if value.len() > MAX_HEADER_VALUE || value.bytes().any(|c| !(0x20..=0x7e).contains(&c)) {
            return Err(Error::Invalid("Header 值无效".into()));
        }
        headers.insert(name.clone(), value.to_owned());
    }
    Ok(Some(headers))
}

/// Normalizes and validates a profile the way legacy `cleanApiProfile` does.
#[allow(clippy::too_many_arguments)]
pub(crate) fn clean_profile(
    agent: &str,
    raw_base_url: &str,
    raw_model: &str,
    provider: Option<&str>,
    protocol: Option<&str>,
    capabilities: Option<serde_json::Value>,
    headers: Option<serde_json::Value>,
) -> Result<ApiProfile> {
    let (default_provider, default_protocol) = match agent {
        "claude" => ("anthropic_compatible", "anthropic"),
        "codex" => ("openai_compatible", "openai_responses"),
        "opencode" | "pi" | "agy" => ("openai_compatible", "openai_chat_completions"),
        _ => return Err(Error::Invalid("Agent 不支持 API Profile".into())),
    };
    let base_url = raw_base_url.trim();
    let model = raw_model.trim();
    if base_url.is_empty() || base_url.len() > MAX_BASE_URL || base_url.contains(['\r', '\n', '\0'])
    {
        return Err(Error::Invalid("API 地址格式无效".into()));
    }
    if model.is_empty() || model.len() > MAX_MODEL || model.contains(['\r', '\n', '\0']) {
        return Err(Error::Invalid("模型名称格式无效".into()));
    }
    let parsed_provider = provider.unwrap_or(default_provider);
    let parsed_protocol = protocol.unwrap_or(default_protocol);
    let valid = match agent {
        "codex" => {
            parsed_provider == "openai_compatible"
                && matches!(
                    parsed_protocol,
                    "openai_responses" | "openai_chat_completions"
                )
        }
        "opencode" | "agy" => {
            parsed_provider == "openai_compatible" && parsed_protocol == "openai_chat_completions"
        }
        "claude" => parsed_provider == "anthropic_compatible" && parsed_protocol == "anthropic",
        "pi" => {
            (parsed_provider == "anthropic_compatible" && parsed_protocol == "anthropic")
                || (parsed_provider == "openai_compatible"
                    && matches!(
                        parsed_protocol,
                        "openai_responses" | "openai_chat_completions"
                    ))
        }
        _ => false,
    };
    if !valid {
        return Err(Error::Invalid(
            "所选 Agent、Provider 与 API 协议不兼容".into(),
        ));
    }
    // url::crate is already in the tree via reqwest.
    let mut url =
        url::Url::parse(base_url).map_err(|_| Error::Invalid("API 地址必须是完整 URL".into()))?;
    // Strip recognized API suffixes so callers may paste the endpoint URL.
    let mut normalized_path = None;
    if !url.cannot_be_a_base() {
        let path = url.path().trim_end_matches('/').to_string();
        let suffixes: &[&str] = match parsed_protocol {
            "openai_responses" => &["/responses"],
            "openai_chat_completions" => &["/chat/completions"],
            _ => &["/v1/messages", "/v1"],
        };
        let stripped = suffixes
            .iter()
            .find_map(|suffix| path.strip_suffix(suffix))
            .unwrap_or(&path)
            .trim_end_matches('/');
        let path = if stripped.is_empty() { "/" } else { stripped };
        url.set_path(path);
        normalized_path = Some(path.to_owned());
    }
    let mut normalized = url.to_string();
    if normalized_path.as_deref() == Some("/") && url.query().is_none() && url.fragment().is_none()
    {
        normalized.truncate(normalized.len() - 1);
    }
    let caps = ModelCapabilities::clean(capabilities.unwrap_or(serde_json::Value::Null))?;
    if parsed_protocol == "openai_chat_completions"
        && let Some(caps) = &caps
        && (caps.context_window.is_some() != caps.max_output_tokens.is_some())
    {
        return Err(Error::Invalid(
            "Chat Completions Profile 的上下文窗口与最大输出必须同时填写或同时留空".into(),
        ));
    }
    let headers = clean_headers(headers)?;
    Ok(ApiProfile {
        provider: parsed_provider.into(),
        protocol: (parsed_protocol != "anthropic").then(|| parsed_protocol.into()),
        base_url: normalized,
        model: model.into(),
        model_capabilities: caps,
        headers,
    })
}

/// Builds a cleaned profile from wire fields, tolerating omitted optionals.
pub(crate) fn clean_profile_inputs(
    agent: &str,
    base_url: &str,
    model: &str,
    provider: Option<&str>,
    protocol: Option<&str>,
    capabilities: Option<serde_json::Value>,
) -> Result<ApiProfile> {
    clean_profile(
        agent,
        base_url,
        model,
        provider,
        protocol,
        capabilities,
        None,
    )
}

/// Custom headers in the CLI's `Name: value` newline-joined form.
pub(crate) fn custom_headers(profile: &ApiProfile) -> String {
    profile
        .headers
        .iter()
        .flatten()
        .map(|(name, value)| format!("{name}: {value}"))
        .collect::<Vec<_>>()
        .join("\n")
}

/// Full endpoint URL for the given API action (`v1/messages` or `v1/models`).
pub(crate) fn endpoint(profile: &ApiProfile, suffix: &str) -> Result<String> {
    let mut url = url::Url::parse(&profile.base_url)
        .map_err(|_| Error::Invalid("API Profile 地址无效".into()))?;
    if url.cannot_be_a_base() {
        return Ok(url.to_string());
    }
    let base = url.path().trim_end_matches('/');
    url.set_path(&format!("{base}{suffix}"));
    Ok(url.to_string())
}

/// Environment overrides for a structured/PTY session bound to an
/// API profile. The profile key is the only credential, inherited native
/// credentials are cleared, and model-capability overrides are pinned per
/// runtime.
pub(crate) fn session_environment(
    root: &std::path::Path,
    profile: &ApiProfile,
    secret: &str,
) -> Vec<(String, String)> {
    if profile.protocol() == "anthropic" {
        return claude_session_environment(root, profile, secret);
    }
    codex_session_environment(root, profile, secret)
}

fn claude_session_environment(
    root: &std::path::Path,
    profile: &ApiProfile,
    secret: &str,
) -> Vec<(String, String)> {
    let caps = profile.model_capabilities.as_ref();
    let context_window = caps
        .and_then(|c| c.context_window)
        .or_else(|| known_codex_model(&profile.model).map(|meta| meta.context_window));
    let reasoning_disabled = caps.and_then(|c| c.reasoning) == Some(false)
        || known_codex_model(&profile.model).is_some_and(|meta| meta.supported_efforts.is_empty());
    let mut environment = vec![
        ("ANTHROPIC_API_KEY".into(), secret.to_owned()),
        ("ANTHROPIC_AUTH_TOKEN".into(), String::new()),
        ("ANTHROPIC_BASE_URL".into(), profile.base_url.clone()),
        ("ANTHROPIC_CUSTOM_HEADERS".into(), custom_headers(profile)),
        ("ANTHROPIC_MODEL".into(), profile.model.clone()),
        ("PROSPERO_API_PROFILE_MODEL".into(), profile.model.clone()),
        ("CLAUDE_CODE_API_BASE_URL".into(), String::new()),
        ("CLAUDE_CODE_OAUTH_TOKEN".into(), String::new()),
        ("CLAUDE_CODE_OAUTH_REFRESH_TOKEN".into(), String::new()),
        ("CLAUDE_CODE_OAUTH_SCOPES".into(), String::new()),
        ("CLAUDE_CODE_USE_BEDROCK".into(), String::new()),
        ("CLAUDE_CODE_USE_VERTEX".into(), String::new()),
        ("CLAUDE_CODE_USE_FOUNDRY".into(), String::new()),
        ("CLAUDE_CODE_USE_GATEWAY".into(), String::new()),
        ("CLAUDE_CODE_EFFORT_LEVEL".into(), String::new()),
        (
            "CLAUDE_CONFIG_DIR".into(),
            root.to_string_lossy().into_owned(),
        ),
        (
            "CLAUDE_CODE_MAX_CONTEXT_TOKENS".into(),
            context_window.map(|v| v.to_string()).unwrap_or_default(),
        ),
        (
            "CLAUDE_CODE_MAX_OUTPUT_TOKENS".into(),
            caps.and_then(|c| c.max_output_tokens)
                .map(|v| v.to_string())
                .unwrap_or_default(),
        ),
        (
            "MAX_THINKING_TOKENS".into(),
            if reasoning_disabled {
                "0".into()
            } else {
                String::new()
            },
        ),
        (
            "CLAUDE_CODE_DISABLE_UNKNOWN_MODEL_WINDOW_ENFORCEMENT".into(),
            if context_window.is_some() {
                "1".into()
            } else {
                String::new()
            },
        ),
        ("CLAUDE_CODE_AUTO_COMPACT_WINDOW".into(), String::new()),
        ("DISABLE_COMPACT".into(), String::new()),
        (
            "PROSPERO_API_PROFILE_VISION".into(),
            if caps.and_then(|c| c.vision) == Some(false) {
                "0"
            } else {
                "1"
            }
            .into(),
        ),
    ];
    // Non-Anthropic-host gateways need nonessential telemetry traffic off and
    // an onboarding marker inside the isolated config root.
    if url::Url::parse(&profile.base_url)
        .ok()
        .and_then(|url| url.host_str().map(|host| host != "api.anthropic.com"))
        .unwrap_or(false)
    {
        prepare_claude_config(root, secret);
        environment.push((
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC".into(),
            "1".into(),
        ));
    }
    environment
}

fn codex_session_environment(
    root: &std::path::Path,
    profile: &ApiProfile,
    secret: &str,
) -> Vec<(String, String)> {
    let mut environment = vec![
        ("OPENAI_API_KEY".into(), secret.to_owned()),
        ("CODEX_API_KEY".into(), String::new()),
        ("CODEX_ACCESS_TOKEN".into(), String::new()),
        ("CODEX_REFRESH_TOKEN".into(), String::new()),
        ("CODEX_HOME".into(), root.to_string_lossy().into_owned()),
        (
            "CODEX_SQLITE_HOME".into(),
            root.to_string_lossy().into_owned(),
        ),
        ("PROSPERO_API_PROFILE_MODEL".into(), profile.model.clone()),
        (
            "PROSPERO_API_PROFILE_MODEL_PROVIDER".into(),
            "prospero".into(),
        ),
        (
            "PROSPERO_API_PROFILE_VISION".into(),
            if profile.model_capabilities.as_ref().and_then(|c| c.vision) == Some(false) {
                "0"
            } else {
                "1"
            }
            .into(),
        ),
    ];
    for (index, (_, value)) in profile
        .headers
        .clone()
        .unwrap_or_default()
        .into_iter()
        .enumerate()
    {
        environment.push((format!("PROSPERO_API_HEADER_{index}"), value));
    }
    environment
}

pub(crate) fn codex_app_server_args(profile: &ApiProfile) -> Vec<String> {
    let (resolved_model, daybreak) =
        crate::agent::codex::parse_codex_daybreak_model(Some(&profile.model));
    let model = resolved_model.as_deref().unwrap_or(&profile.model);
    let mut args = vec![
        "-c".into(),
        format!("model_provider={}", toml_string("prospero")),
        "-c".into(),
        format!("model={}", toml_string(model)),
        "-c".into(),
        format!(
            "model_providers.prospero.name={}",
            toml_string("Prospero external API")
        ),
        "-c".into(),
        format!(
            "model_providers.prospero.base_url={}",
            toml_string(&profile.base_url)
        ),
        "-c".into(),
        format!(
            "model_providers.prospero.env_key={}",
            toml_string("OPENAI_API_KEY")
        ),
        "-c".into(),
        format!(
            "model_providers.prospero.wire_api={}",
            toml_string("responses")
        ),
        "-c".into(),
        "model_providers.prospero.requires_openai_auth=false".into(),
        "-c".into(),
        "model_providers.prospero.capabilities.cyber_access_programs=true".into(),
        "-c".into(),
        "features.api_key_cyber_access_programs=true".into(),
    ];
    if daybreak {
        args.push("-c".into());
        args.push("daybreak=true".into());
    }
    for (index, (name, _)) in profile
        .headers
        .clone()
        .unwrap_or_default()
        .into_iter()
        .enumerate()
    {
        args.push("-c".into());
        args.push(format!(
            "model_providers.prospero.env_http_headers.{}={}",
            toml_string(&name),
            toml_string(&format!("PROSPERO_API_HEADER_{index}"))
        ));
    }
    let context_window = profile
        .model_capabilities
        .as_ref()
        .and_then(|caps| caps.context_window)
        .or_else(|| known_codex_model(&profile.model).map(|meta| meta.context_window));
    if let Some(context) = context_window {
        args.push("-c".into());
        args.push(format!("model_context_window={context}"));
    }
    if profile
        .model_capabilities
        .as_ref()
        .and_then(|caps| caps.reasoning)
        == Some(false)
    {
        args.push("-c".into());
        args.push("model_reasoning_summary=\"none\"".into());
    }
    args
}

fn toml_string(value: &str) -> String {
    serde_json::to_string(value).unwrap_or_else(|_| "\"\"".into())
}

/// File name of the per-account Codex model catalog inside `CODEX_HOME`.
pub(crate) const CODEX_MODEL_CATALOG: &str = "prospero-models.json";

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct KnownModelMetadata {
    pub context_window: i64,
    pub supported_efforts: Vec<String>,
    pub description: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct KnownModelsFile {
    #[serde(default = "default_catalog_version")]
    _version: u32,
    #[serde(default)]
    models: Vec<KnownModelJsonEntry>,
    #[serde(default)]
    fallback_1m: Option<KnownModelFallbackJson>,
}

fn default_catalog_version() -> u32 {
    1
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct KnownModelJsonEntry {
    #[serde(default)]
    slug: Option<String>,
    #[serde(default)]
    slugs: Vec<String>,
    #[serde(default)]
    prefixes: Vec<String>,
    context_window: i64,
    #[serde(default)]
    context_window_1m: Option<i64>,
    #[serde(default)]
    supported_efforts: Vec<String>,
    #[serde(default)]
    description: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct KnownModelFallbackJson {
    context_window: i64,
    #[serde(default)]
    supported_efforts: Vec<String>,
    #[serde(default)]
    description: Option<String>,
}

#[derive(Debug, Clone)]
struct KnownModelRule {
    context_window: i64,
    context_window_1m: Option<i64>,
    supported_efforts: Vec<String>,
    description: String,
}

impl KnownModelRule {
    fn resolve(&self, has_1m: bool) -> KnownModelMetadata {
        KnownModelMetadata {
            context_window: if has_1m {
                self.context_window_1m.unwrap_or(1_000_000)
            } else {
                self.context_window
            },
            supported_efforts: self.supported_efforts.clone(),
            description: self.description.clone(),
        }
    }
}

#[derive(Debug, Clone)]
struct MergedKnownModels {
    exact: HashMap<String, KnownModelRule>,
    prefixes: Vec<(String, KnownModelRule)>,
    fallback_1m: KnownModelMetadata,
}

type FileSignature = Option<(SystemTime, u64)>;

struct CachedKnownModels {
    signatures: Vec<(PathBuf, FileSignature)>,
    catalog: MergedKnownModels,
}

static KNOWN_MODELS_HOME: OnceLock<PathBuf> = OnceLock::new();
static BUILTIN_KNOWN_MODELS: LazyLock<KnownModelsFile> = LazyLock::new(|| {
    serde_json::from_str(include_str!("known-models.json"))
        .expect("embedded accounts/known-models.json must be valid JSON")
});
static KNOWN_MODELS_CACHE: LazyLock<Mutex<Option<CachedKnownModels>>> =
    LazyLock::new(|| Mutex::new(None));

/// Records the active Prospero daemon home directory so `<home>/model-sources/known-models.json`
/// can hot-reload external model metadata without recompiling Rust.
pub fn set_known_models_home(dir: &Path) {
    let _ = KNOWN_MODELS_HOME.set(dir.to_path_buf());
}

fn known_model_override_paths() -> Vec<PathBuf> {
    let mut paths = Vec::new();
    if let Ok(exe) = std::env::current_exe()
        && let Some(dir) = exe.parent()
    {
        paths.push(dir.join("known-models.json"));
    }
    if let Some(home) = KNOWN_MODELS_HOME.get().cloned().or_else(|| {
        std::env::var_os("PROSPERO_HOME")
            .filter(|raw| !raw.is_empty())
            .map(PathBuf::from)
    }) {
        paths.push(home.join("model-sources").join("known-models.json"));
    }
    if let Some(explicit) = std::env::var_os("PROSPERO_KNOWN_MODELS_FILE")
        .filter(|raw| !raw.is_empty())
        .map(PathBuf::from)
    {
        paths.push(explicit);
    }
    paths
}

fn file_signature(path: &Path) -> FileSignature {
    let meta = std::fs::metadata(path).ok()?;
    let modified = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
    Some((modified, meta.len()))
}

fn build_merged_known_models(extra_files: &[KnownModelsFile]) -> MergedKnownModels {
    let mut exact = HashMap::new();
    let mut prefix_map: HashMap<String, KnownModelRule> = HashMap::new();
    let mut fallback_1m = KnownModelMetadata {
        context_window: 1_000_000,
        supported_efforts: vec!["low".into(), "medium".into(), "high".into()],
        description: "Prospero 1M model source".into(),
    };

    for file in std::iter::once(&*BUILTIN_KNOWN_MODELS).chain(extra_files.iter()) {
        if let Some(fb) = &file.fallback_1m
            && fb.context_window > 0
        {
            fallback_1m = KnownModelMetadata {
                context_window: fb.context_window,
                supported_efforts: fb.supported_efforts.clone(),
                description: fb
                    .description
                    .clone()
                    .unwrap_or_else(|| "Prospero 1M model source".into()),
            };
        }
        for entry in &file.models {
            if entry.context_window <= 0 {
                continue;
            }
            let rule = KnownModelRule {
                context_window: entry.context_window,
                context_window_1m: entry.context_window_1m.filter(|cw| *cw > 0),
                supported_efforts: entry.supported_efforts.clone(),
                description: entry
                    .description
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .unwrap_or("Prospero model source")
                    .to_owned(),
            };
            for raw in entry.slug.iter().chain(entry.slugs.iter()) {
                let normalized = raw.trim().to_ascii_lowercase();
                if !normalized.is_empty() {
                    exact.insert(normalized, rule.clone());
                }
            }
            for raw_prefix in &entry.prefixes {
                let normalized = raw_prefix.trim().to_ascii_lowercase();
                if !normalized.is_empty() {
                    prefix_map.insert(normalized, rule.clone());
                }
            }
        }
    }

    let mut prefixes: Vec<(String, KnownModelRule)> = prefix_map.into_iter().collect();
    prefixes.sort_by(|a, b| b.0.len().cmp(&a.0.len()).then_with(|| a.0.cmp(&b.0)));

    MergedKnownModels {
        exact,
        prefixes,
        fallback_1m,
    }
}

fn load_catalog_for_paths(paths: &[PathBuf]) -> MergedKnownModels {
    let mut extras = Vec::new();
    for path in paths {
        let Ok(raw) = std::fs::read_to_string(path) else {
            continue;
        };
        match serde_json::from_str::<KnownModelsFile>(&raw) {
            Ok(parsed) => extras.push(parsed),
            Err(err) => {
                eprintln!(
                    "prosperod-rs: ignoring invalid known-models file {}: {err}",
                    path.display()
                );
            }
        }
    }
    build_merged_known_models(&extras)
}

fn current_known_models() -> MergedKnownModels {
    let paths = known_model_override_paths();
    let signatures: Vec<(PathBuf, FileSignature)> = paths
        .into_iter()
        .map(|path| {
            let sig = file_signature(&path);
            (path, sig)
        })
        .collect();

    if let Ok(mut guard) = KNOWN_MODELS_CACHE.lock() {
        if let Some(cached) = guard.as_ref()
            && cached.signatures == signatures
        {
            return cached.catalog.clone();
        }
        let path_refs: Vec<PathBuf> = signatures
            .iter()
            .filter_map(|(path, sig)| sig.as_ref().map(|_| path.clone()))
            .collect();
        let catalog = load_catalog_for_paths(&path_refs);
        *guard = Some(CachedKnownModels {
            signatures,
            catalog: catalog.clone(),
        });
        return catalog;
    }

    build_merged_known_models(&[])
}

fn lookup_known_model(catalog: &MergedKnownModels, model: &str) -> Option<KnownModelMetadata> {
    let (resolved, _) = crate::agent::codex::parse_codex_daybreak_model(Some(model));
    let lower = resolved
        .as_deref()
        .unwrap_or(model)
        .trim()
        .to_ascii_lowercase();
    let (slug, has_1m) = match lower.strip_suffix("[1m]") {
        Some(base) => (base.trim(), true),
        None => (lower.as_str(), false),
    };
    let slug = slug.rsplit('/').next().unwrap_or(slug);
    if let Some(rule) = catalog.exact.get(slug) {
        return Some(rule.resolve(has_1m));
    }
    if let Some((_, rule)) = catalog
        .prefixes
        .iter()
        .find(|(prefix, _)| slug.starts_with(prefix.as_str()))
    {
        return Some(rule.resolve(has_1m));
    }
    if has_1m {
        return Some(catalog.fallback_1m.clone());
    }
    None
}

/// Published model metadata for endpoints whose vendors document a Codex
/// catalog (Zhipu GLM Coding Plan, DeepSeek, Seed, GPT gateways), loaded from
/// built-in `known-models.json` plus hot-reloaded external JSON overlays.
pub(crate) fn known_codex_model(model: &str) -> Option<KnownModelMetadata> {
    let catalog = current_known_models();
    lookup_known_model(&catalog, model)
}

fn effort_rank(effort: &str) -> Option<usize> {
    match effort.trim().to_ascii_lowercase().as_str() {
        "none" | "off" => Some(0),
        "minimal" => Some(1),
        "low" => Some(2),
        "medium" => Some(3),
        "high" => Some(4),
        "xhigh" => Some(5),
        "max" => Some(6),
        "ultra" => Some(7),
        _ => None,
    }
}

fn clamp_effort_to_supported(effort: &str, supported: &[String]) -> Option<String> {
    if supported.is_empty() {
        return None;
    }
    let trimmed = effort.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(exact) = supported
        .iter()
        .find(|item| item.eq_ignore_ascii_case(trimmed))
    {
        return Some(exact.clone());
    }
    let target_rank = effort_rank(trimmed)?;
    if target_rank == 0 {
        return None;
    }
    supported
        .iter()
        .filter_map(|item| effort_rank(item).map(|rank| (rank, item)))
        .filter(|(rank, _)| *rank <= target_rank)
        .max_by_key(|(rank, _)| *rank)
        .or_else(|| {
            supported
                .iter()
                .filter_map(|item| effort_rank(item).map(|rank| (rank, item)))
                .min_by_key(|(rank, _)| *rank)
        })
        .map(|(_, item)| item.clone())
        .or_else(|| supported.last().cloned())
}

/// Supported reasoning efforts for an API profile, preferring explicit route
/// capabilities and falling back to published model metadata when omitted.
pub(crate) fn profile_supported_efforts(profile: &ApiProfile) -> Vec<String> {
    let caps = profile.model_capabilities.as_ref();
    if caps.and_then(|c| c.reasoning) == Some(false) {
        return Vec::new();
    }
    if let Some(efforts) = caps.and_then(|c| c.supported_efforts.clone()) {
        return efforts;
    }
    known_codex_model(&profile.model)
        .map(|meta| meta.supported_efforts)
        .unwrap_or_default()
}

/// Normalizes or clamps a requested reasoning effort against a known model slug.
pub(crate) fn normalize_known_model_effort(model: &str, effort: Option<&str>) -> Option<String> {
    let effort = effort?.trim();
    if effort.is_empty() {
        return None;
    }
    let Some(meta) = known_codex_model(model) else {
        return Some(effort.to_owned());
    };
    clamp_effort_to_supported(effort, &meta.supported_efforts)
}

/// Normalizes or clamps a requested reasoning effort against an API profile's
/// capabilities and known model metadata so unsupported levels (e.g. `max` or
/// `xhigh` on a model that only supports `low`/`medium`/`high`, or any effort
/// on a `reasoning: false` model) never cause CLI or gateway warnings/errors.
pub(crate) fn normalize_profile_effort(
    profile: &ApiProfile,
    effort: Option<&str>,
) -> Option<String> {
    let effort = effort?.trim();
    if effort.is_empty() {
        return None;
    }
    let caps = profile.model_capabilities.as_ref();
    if caps.and_then(|c| c.reasoning) == Some(false) {
        return None;
    }
    if let Some(supported) = caps.and_then(|c| c.supported_efforts.as_ref()) {
        return clamp_effort_to_supported(effort, supported);
    }
    normalize_known_model_effort(&profile.model, Some(effort))
}

/// Codex warns "Model metadata … not found" and falls back to generic limits for
/// any slug outside its built-in catalog. Builds the entry Codex would otherwise
/// lack, or `None` when nothing reliable is known about the context window.
pub(crate) fn codex_model_catalog(profile: &ApiProfile) -> Option<serde_json::Value> {
    let caps = profile.model_capabilities.as_ref();
    let known = known_codex_model(&profile.model);
    let context = caps
        .and_then(|caps| caps.context_window)
        .or_else(|| known.as_ref().map(|meta| meta.context_window))?;
    let efforts: Vec<String> = caps
        .and_then(|caps| caps.supported_efforts.clone())
        .unwrap_or_else(|| {
            known
                .as_ref()
                .map(|meta| meta.supported_efforts.clone())
                .unwrap_or_default()
        });
    let reasoning = caps.and_then(|caps| caps.reasoning).unwrap_or(true);
    let default_effort = efforts
        .last()
        .cloned()
        .unwrap_or_else(|| if reasoning { "medium" } else { "none" }.into());
    let input_modalities = if caps.and_then(|caps| caps.vision) == Some(true) {
        serde_json::json!(["text", "image"])
    } else {
        serde_json::json!(["text"])
    };
    let description = known
        .as_ref()
        .map(|meta| meta.description.as_str())
        .unwrap_or("Prospero model source");
    let build_entry = |slug: &str| {
        serde_json::json!({
            "slug": slug,
            "display_name": slug,
            "description": description,
            "default_reasoning_level": default_effort,
            "supported_reasoning_levels": efforts
                .iter()
                .map(|effort| serde_json::json!({ "effort": effort, "description": effort }))
                .collect::<Vec<_>>(),
            "shell_type": "shell_command",
            "visibility": "list",
            "supported_in_api": true,
            "priority": 0,
            "base_instructions": "",
            "supports_reasoning_summaries": reasoning,
            "default_reasoning_summary": "none",
            "support_verbosity": false,
            "apply_patch_tool_type": "freeform",
            "truncation_policy": { "mode": "bytes", "limit": 10000 },
            "context_window": context,
            "max_context_window": context,
            "effective_context_window_percent": 95,
            "supports_parallel_tool_calls": caps.and_then(|caps| caps.tools).unwrap_or(true),
            "experimental_supported_tools": [],
            "input_modalities": input_modalities,
            "available_access_programs": {
                "cyber": ["standard", "daybreak_blue"]
            },
        })
    };
    let (resolved, _) = crate::agent::codex::parse_codex_daybreak_model(Some(&profile.model));
    let mut models = vec![build_entry(&profile.model)];
    if let Some(resolved) = resolved
        && resolved != profile.model
    {
        models.push(build_entry(&resolved));
    }
    Some(serde_json::json!({ "models": models }))
}

/// Writes the account's model catalog and points the account's own
/// `config.toml` at it. Only `model_catalog_json` is touched so settings Codex
/// persists there (trusted projects, notices) survive every launch; the shared
/// `~/.codex` of the native account is never involved.
pub(crate) fn install_codex_model_catalog(
    root: &std::path::Path,
    profile: &ApiProfile,
) -> Result<()> {
    let catalog_path = root.join(CODEX_MODEL_CATALOG);
    let config_path = root.join("config.toml");
    let mut config = match std::fs::read_to_string(&config_path) {
        Ok(source) => toml::from_str::<toml::Table>(&source)
            .map_err(|_| Error::Invalid("Codex 账号 config.toml 无效".into()))?,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => toml::Table::new(),
        Err(error) => return Err(error.into()),
    };
    let Some(catalog) = codex_model_catalog(profile) else {
        if config.remove("model_catalog_json").is_some() {
            std::fs::write(
                &config_path,
                toml::to_string(&config)
                    .map_err(|_| Error::Invalid("Codex 账号 config.toml 无效".into()))?,
            )?;
        }
        let _ = std::fs::remove_file(&catalog_path);
        return Ok(());
    };
    std::fs::write(&catalog_path, serde_json::to_vec_pretty(&catalog)?)?;
    let path = catalog_path.to_string_lossy().into_owned();
    if config
        .get("model_catalog_json")
        .and_then(toml::Value::as_str)
        != Some(path.as_str())
    {
        config.insert("model_catalog_json".into(), toml::Value::String(path));
        std::fs::write(
            &config_path,
            toml::to_string(&config)
                .map_err(|_| Error::Invalid("Codex 账号 config.toml 无效".into()))?,
        )?;
    }
    Ok(())
}

/// Ensures `<root>/.claude.json` records completed onboarding and approves the
/// profile API key suffix so a profile session never opens first-run or
/// custom-API-key confirmation prompts against a third-party endpoint.
fn prepare_claude_config(root: &std::path::Path, secret: &str) {
    use std::io::Write;
    let path = root.join(".claude.json");
    let mut config = match std::fs::read_to_string(&path) {
        Ok(raw) => match serde_json::from_str::<serde_json::Value>(&raw) {
            Ok(value) if value.is_object() => value,
            _ => return,
        },
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            serde_json::json!({})
        }
        Err(_) => return,
    };
    let key_suffix: String = {
        let chars: Vec<char> = secret.trim().chars().collect();
        let start = chars.len().saturating_sub(20);
        chars[start..].iter().collect()
    };
    let onboarding_done =
        config.get("hasCompletedOnboarding") == Some(&serde_json::Value::Bool(true));
    let key_approved = key_suffix.is_empty()
        || config
            .get("customApiKeyResponses")
            .and_then(|v| v.get("approved"))
            .and_then(|v| v.as_array())
            .is_some_and(|arr| arr.iter().any(|item| item.as_str() == Some(&key_suffix)));
    if onboarding_done && key_approved {
        return;
    }
    config["hasCompletedOnboarding"] = serde_json::Value::Bool(true);
    if !key_suffix.is_empty() {
        let responses = config
            .as_object_mut()
            .expect("config is object")
            .entry("customApiKeyResponses")
            .or_insert_with(|| serde_json::json!({ "approved": [], "rejected": [] }));
        if !responses.is_object() {
            *responses = serde_json::json!({ "approved": [], "rejected": [] });
        }
        let obj = responses.as_object_mut().expect("responses is object");
        let approved = obj
            .entry("approved")
            .or_insert_with(|| serde_json::json!([]));
        if let Some(arr) = approved.as_array_mut() {
            if !arr.iter().any(|item| item.as_str() == Some(&key_suffix)) {
                arr.push(serde_json::Value::String(key_suffix));
            }
        } else {
            *approved = serde_json::json!([key_suffix]);
        }
        obj.entry("rejected")
            .or_insert_with(|| serde_json::json!([]));
    }
    let Ok(body) = serde_json::to_vec_pretty(&config) else {
        return;
    };
    if let Ok(file) = std::fs::File::create(&path) {
        let mut file = file;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = file.set_permissions(std::fs::Permissions::from_mode(0o600));
        }
        let _ = file.write_all(&body);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn profile(protocol: Option<&str>) -> ApiProfile {
        ApiProfile {
            provider: if protocol == Some("anthropic") || protocol.is_none() {
                "anthropic_compatible"
            } else {
                "openai_compatible"
            }
            .into(),
            protocol: protocol.map(str::to_owned),
            base_url: "https://gateway.example/v1".into(),
            model: "test".into(),
            model_capabilities: None,
            headers: None,
        }
    }

    fn codex_profile(model: &str, caps: Option<ModelCapabilities>) -> ApiProfile {
        ApiProfile {
            model: model.into(),
            model_capabilities: caps,
            ..profile(Some("openai_responses"))
        }
    }

    #[test]
    fn codex_catalog_uses_published_glm_metadata() {
        let catalog = codex_model_catalog(&codex_profile("glm-5.3", None)).expect("known model");
        let entry = &catalog["models"][0];
        assert_eq!(entry["slug"], "glm-5.3");
        assert_eq!(entry["context_window"], 1_048_576);
        assert_eq!(entry["default_reasoning_level"], "max");
        let efforts: Vec<_> = entry["supported_reasoning_levels"]
            .as_array()
            .unwrap()
            .iter()
            .map(|level| level["effort"].as_str().unwrap())
            .collect();
        assert_eq!(efforts, ["low", "medium", "high", "max"]);

        let flash_catalog = codex_model_catalog(&codex_profile("glm-5.3-flash", None)).unwrap();
        assert_eq!(flash_catalog["models"][0]["context_window"], 1_048_576);
        assert_eq!(flash_catalog["models"][0]["default_reasoning_level"], "max");

        let turbo_catalog = codex_model_catalog(&codex_profile("glm-5-turbo", None)).unwrap();
        assert_eq!(turbo_catalog["models"][0]["context_window"], 204_800);
        assert_eq!(turbo_catalog["models"][0]["default_reasoning_level"], "max");
    }

    #[test]
    fn codex_catalog_prefers_route_capabilities_and_skips_unknown_models() {
        let caps = ModelCapabilities {
            context_window: Some(64_000),
            supported_efforts: Some(vec!["low".into(), "medium".into()]),
            vision: Some(true),
            max_output_tokens: None,
            tools: None,
            reasoning: None,
        };
        let catalog = codex_model_catalog(&codex_profile("glm-5.3", Some(caps))).unwrap();
        assert_eq!(catalog["models"][0]["context_window"], 64_000);
        assert_eq!(catalog["models"][0]["default_reasoning_level"], "medium");
        assert_eq!(
            catalog["models"][0]["input_modalities"],
            serde_json::json!(["text", "image"])
        );
        assert!(codex_model_catalog(&codex_profile("vendor-mystery", None)).is_none());
    }

    #[test]
    fn codex_catalog_install_preserves_account_config() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(
            root.path().join("config.toml"),
            "[projects.\"/work\"]\ntrust_level = \"trusted\"\n",
        )
        .unwrap();
        install_codex_model_catalog(root.path(), &codex_profile("glm-5-turbo", None)).unwrap();
        let config: toml::Table =
            toml::from_str(&std::fs::read_to_string(root.path().join("config.toml")).unwrap())
                .unwrap();
        let catalog_path = root.path().join(CODEX_MODEL_CATALOG);
        assert_eq!(config["model_catalog_json"].as_str(), catalog_path.to_str());
        assert_eq!(
            config["projects"]["/work"]["trust_level"].as_str(),
            Some("trusted")
        );
        let catalog: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&catalog_path).unwrap()).unwrap();
        assert_eq!(catalog["models"][0]["context_window"], 204_800);

        // A route switched to an unknown model drops the stale catalog again.
        install_codex_model_catalog(root.path(), &codex_profile("vendor-mystery", None)).unwrap();
        let config: toml::Table =
            toml::from_str(&std::fs::read_to_string(root.path().join("config.toml")).unwrap())
                .unwrap();
        assert!(config.get("model_catalog_json").is_none());
        assert!(config.get("projects").is_some());
        assert!(!catalog_path.exists());
    }

    #[test]
    fn profile_protocol_selects_execution_engine() {
        assert_eq!(
            agent_kind(&profile(None)),
            crate::protocol::AgentKind::Claude
        );
        assert_eq!(
            agent_kind(&profile(Some("anthropic"))),
            crate::protocol::AgentKind::Claude
        );
        assert_eq!(
            agent_kind(&profile(Some("openai_responses"))),
            crate::protocol::AgentKind::Codex
        );
        assert_eq!(
            agent_kind(&profile(Some("openai_chat_completions"))),
            crate::protocol::AgentKind::Opencode
        );
    }

    #[test]
    fn profile_validation_accepts_permissive_external_urls() {
        let profile = clean_profile_inputs(
            "claude",
            "https://user:pass@gateway.example.com/v1/messages?token=1#frag",
            "claude-test",
            None,
            None,
            Some(serde_json::Value::Null),
        )
        .unwrap();
        assert_eq!(
            profile.base_url,
            "https://user:pass@gateway.example.com/?token=1#frag"
        );
        assert_eq!(
            endpoint(&profile, "/v1/messages").unwrap(),
            "https://user:pass@gateway.example.com/v1/messages?token=1#frag"
        );

        let ftp = clean_profile_inputs(
            "claude",
            "ftp://gateway.example.com/v1/messages",
            "claude-test",
            None,
            None,
            Some(serde_json::Value::Null),
        )
        .unwrap();
        assert_eq!(ftp.base_url, "ftp://gateway.example.com");
        assert_eq!(
            endpoint(&ftp, "/v1/messages").unwrap(),
            "ftp://gateway.example.com/v1/messages"
        );
    }

    #[test]
    fn deepseek_and_1m_models_build_catalog_and_clamp_effort() {
        let ds_flash = codex_profile("DeepSeek-V4.1-Flash", None);
        let catalog = codex_model_catalog(&ds_flash).expect("known deepseek model");
        assert_eq!(catalog["models"][0]["slug"], "DeepSeek-V4.1-Flash");
        assert_eq!(catalog["models"][0]["context_window"], 1_000_000);
        assert_eq!(
            codex_model_catalog(&codex_profile("deepseek-v4.1-flash-1214", None)).unwrap()["models"]
                [0]["context_window"],
            1_000_000
        );
        assert_eq!(
            codex_model_catalog(&codex_profile("deepseek-v4-pro", None)).unwrap()["models"][0]["context_window"],
            1_000_000
        );
        assert_eq!(
            normalize_profile_effort(&ds_flash, Some("max")).as_deref(),
            Some("high")
        );
        assert_eq!(
            normalize_profile_effort(&ds_flash, Some("xhigh")).as_deref(),
            Some("high")
        );
        assert_eq!(
            normalize_profile_effort(&ds_flash, Some("medium")).as_deref(),
            Some("medium")
        );

        let ds_1m = codex_profile("DeepSeek-V4-Flash[1m]", None);
        let catalog_1m = codex_model_catalog(&ds_1m).expect("known 1m model");
        assert_eq!(catalog_1m["models"][0]["context_window"], 1_000_000);

        let ds_chat = codex_profile("deepseek-chat", None);
        assert_eq!(normalize_profile_effort(&ds_chat, Some("high")), None);

        let root = tempfile::tempdir().unwrap();
        let env = claude_session_environment(
            root.path(),
            &ApiProfile {
                model: "deepseek-v4-flash".into(),
                ..profile(Some("anthropic"))
            },
            "test-secret-1234567890abcdef1234567890",
        );
        assert!(env.contains(&("CLAUDE_CODE_MAX_CONTEXT_TOKENS".into(), "1000000".into())));
        assert!(env.contains(&(
            "CLAUDE_CODE_DISABLE_UNKNOWN_MODEL_WINDOW_ENFORCEMENT".into(),
            "1".into()
        )));
        assert!(env.contains(&("CLAUDE_CODE_EFFORT_LEVEL".into(), String::new())));
        let claude_json: serde_json::Value =
            serde_json::from_slice(&std::fs::read(root.path().join(".claude.json")).unwrap())
                .unwrap();
        assert_eq!(claude_json["hasCompletedOnboarding"], true);
        assert_eq!(
            claude_json["customApiKeyResponses"]["approved"],
            serde_json::json!(["7890abcdef1234567890"])
        );

        let codex_args = codex_app_server_args(&codex_profile(
            "glm-5.4",
            Some(ModelCapabilities {
                context_window: Some(200_000),
                reasoning: Some(false),
                ..ModelCapabilities::default()
            }),
        ));
        assert!(
            !codex_args
                .iter()
                .any(|arg| arg.starts_with("default_subagent_model=")
                    || arg.starts_with("model_supports_reasoning_summaries="))
        );
        assert!(
            codex_args
                .iter()
                .any(|arg| arg == "model_reasoning_summary=\"none\"")
        );
    }

    #[test]
    fn external_known_models_overlay_hot_reloads_and_matches_prefixes() {
        // Built-in prefix rule covers future date-stamped DeepSeek snapshots automatically.
        let prefix_meta = known_codex_model("deepseek-v4.1-flash-1217").expect("prefix match");
        assert_eq!(prefix_meta.context_window, 1_000_000);
        assert_eq!(prefix_meta.supported_efforts, vec!["low", "medium", "high"]);

        let dir = tempfile::tempdir().unwrap();
        let override_path = dir.path().join("known-models.json");
        std::fs::write(
            &override_path,
            r#"{
                "version": 1,
                "models": [
                    {
                        "slugs": ["vendor-custom-1217"],
                        "contextWindow": 512000,
                        "supportedEfforts": ["low", "high", "max"],
                        "description": "Custom 1217 Model"
                    },
                    {
                        "slug": "deepseek-flash",
                        "contextWindow": 2000000,
                        "supportedEfforts": ["medium", "high"],
                        "description": "Overridden Flash"
                    }
                ]
            }"#,
        )
        .unwrap();

        let catalog = load_catalog_for_paths(std::slice::from_ref(&override_path));
        let custom = lookup_known_model(&catalog, "vendor-custom-1217").expect("custom entry");
        assert_eq!(custom.context_window, 512_000);
        assert_eq!(custom.supported_efforts, vec!["low", "high", "max"]);
        assert_eq!(custom.description, "Custom 1217 Model");

        let overridden = lookup_known_model(&catalog, "deepseek-flash").expect("overridden flash");
        assert_eq!(overridden.context_window, 2_000_000);
        assert_eq!(overridden.supported_efforts, vec!["medium", "high"]);

        // Malformed override JSON safely falls back to the built-in catalog.
        let bad_path = dir.path().join("broken-known-models.json");
        std::fs::write(&bad_path, "{ not valid json").unwrap();
        let fallback_catalog = load_catalog_for_paths(&[bad_path]);
        assert!(lookup_known_model(&fallback_catalog, "vendor-custom-1217").is_none());
        assert_eq!(
            lookup_known_model(&fallback_catalog, "deepseek-flash")
                .unwrap()
                .context_window,
            1_000_000
        );
    }

    #[test]
    fn raw_authorization_helpers_preserve_scheme_secrets() {
        assert!(!uses_raw_authorization("test-key"));
        assert_eq!(
            format_authorization_header("  test-key  "),
            "Bearer test-key"
        );

        for value in ["example://test-value", "custom+v2.dev-1://sample"] {
            assert!(uses_raw_authorization(value));
            assert_eq!(format_authorization_header(&format!("  {value}  ")), value);
        }

        for invalid in [
            "example://two words",
            "://missing-scheme",
            "example://",
            "bad_scheme://value",
        ] {
            assert!(!uses_raw_authorization(invalid));
        }
    }
}
