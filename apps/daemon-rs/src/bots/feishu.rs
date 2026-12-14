use std::collections::{HashMap, HashSet, VecDeque};
use std::fmt;
use std::sync::Arc;
use std::time::{Duration, Instant};

use base64::{Engine, engine::general_purpose::STANDARD};
use futures_util::{SinkExt, StreamExt};
use reqwest::Client;
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::{Mutex, mpsc, watch};
use tokio_tungstenite::tungstenite::Message as WsMessage;
use url::Url;

use super::pbbp2::{
    ChunkAssembler, FRAME_TYPE_CONTROL, FRAME_TYPE_DATA, HEADER_MESSAGE_ID, HEADER_SEQ, HEADER_SUM,
    HEADER_TYPE, MESSAGE_TYPE_EVENT, MESSAGE_TYPE_PONG, PbbpFrame,
};
use super::{
    BotFeishuProbeResult, BotFeishuRuntimeStatus, BotThreadChannel, BotsSupervisor,
    FeishuAccessPolicy, FeishuConnectionState, FeishuDomain, FeishuGroupTrigger,
    FeishuMemoryTurnInput, FeishuThreadMetadata,
};
use crate::agent::{ApprovalPolicy, AttachmentInput, MAX_ATTACHMENTS, image_mime};
use crate::database::now;
use crate::error::{Error, Result};
use crate::protocol::{MessageRole, SessionStatus, TimelineBody, TimelineQuery, TimelineTextQuery};

const MAX_SEEN_IDS: usize = 1024;
const STREAM_THROTTLE: Duration = Duration::from_millis(1000);
const MAX_WATCH_DURATION: Duration = Duration::from_secs(15 * 60);
const MAX_CARD_CHARS: usize = 8_000;
const MAX_FEISHU_IMAGES: usize = MAX_ATTACHMENTS;
const MAX_FEISHU_IMAGE_BYTES: usize = 6 * 1024 * 1024;
const MAX_FEISHU_TOTAL_B64_CHARS: usize = 15 * 1024 * 1024;
const FEISHU_RESOURCE_TIMEOUT: Duration = Duration::from_secs(20);

#[derive(Clone)]
pub struct FeishuWorkerConfig {
    pub bot_id: String,
    pub worker_generation: u64,
    pub bot_name: String,
    pub domain: FeishuDomain,
    pub app_id: String,
    pub app_secret: String,
    #[allow(dead_code)]
    pub group_trigger: FeishuGroupTrigger,
    #[allow(dead_code)]
    pub streaming_card: bool,
}

impl fmt::Debug for FeishuWorkerConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("FeishuWorkerConfig")
            .field("bot_id", &self.bot_id)
            .field("worker_generation", &self.worker_generation)
            .field("bot_name", &self.bot_name)
            .field("domain", &self.domain)
            .field("app_id", &self.app_id)
            .field(
                "app_secret",
                &if self.app_secret.is_empty() {
                    ""
                } else {
                    "[REDACTED]"
                },
            )
            .finish()
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "PascalCase")]
struct EndpointClientConfig {
    #[allow(dead_code)]
    #[serde(default)]
    reconnect_count: Option<i64>,
    #[serde(default)]
    reconnect_interval: Option<u64>,
    #[serde(default)]
    reconnect_nonce: Option<u64>,
    #[serde(default)]
    ping_interval: Option<u64>,
}

#[derive(Debug, Deserialize)]
struct EndpointData {
    #[serde(rename = "URL")]
    url: String,
    #[serde(rename = "ClientConfig", default)]
    client_config: Option<EndpointClientConfig>,
}

#[derive(Debug, Deserialize)]
struct EndpointResponse {
    code: i64,
    #[serde(default)]
    msg: String,
    #[serde(default)]
    data: Option<EndpointData>,
}

#[derive(Debug, Clone)]
struct CachedTenantToken {
    token: String,
    expires_at: Instant,
}

#[derive(Debug, Clone)]
struct CachedName {
    value: Option<String>,
    expires_at: Instant,
}

const NAME_CACHE_HIT_TTL: Duration = Duration::from_secs(30 * 60);
const NAME_CACHE_MISS_TTL: Duration = Duration::from_secs(5 * 60);

async fn cached_name_lookup<F, Fut>(
    cache: &Mutex<HashMap<String, CachedName>>,
    key: &str,
    fetcher: F,
) -> Option<String>
where
    F: FnOnce() -> Fut,
    Fut: std::future::Future<Output = Option<String>>,
{
    let trimmed = key.trim();
    if trimmed.is_empty() {
        return None;
    }
    {
        let guard = cache.lock().await;
        if let Some(entry) = guard.get(trimmed)
            && entry.expires_at > Instant::now()
        {
            return entry.value.clone();
        }
    }
    let fetched = fetcher().await;
    let ttl = if fetched.is_some() {
        NAME_CACHE_HIT_TTL
    } else {
        NAME_CACHE_MISS_TTL
    };
    let mut guard = cache.lock().await;
    if guard.len() > MAX_SEEN_IDS {
        guard.clear();
    }
    guard.insert(
        trimmed.to_owned(),
        CachedName {
            value: fetched.clone(),
            expires_at: Instant::now() + ttl,
        },
    );
    fetched
}

#[derive(Clone)]
pub struct FeishuApiClient {
    http: Client,
    base_url: String,
    app_id: String,
    app_secret: String,
    token_cache: Arc<Mutex<Option<CachedTenantToken>>>,
    chat_name_cache: Arc<Mutex<HashMap<String, CachedName>>>,
    user_name_cache: Arc<Mutex<HashMap<String, CachedName>>>,
}

impl FeishuApiClient {
    pub fn new(domain: FeishuDomain, app_id: String, app_secret: String) -> Result<Self> {
        let http = Client::builder()
            .timeout(Duration::from_secs(15))
            .build()
            .map_err(|error| Error::Invalid(format!("无法初始化飞书 HTTP 客户端：{error}")))?;
        Ok(Self {
            http,
            base_url: domain.base_url().to_owned(),
            app_id,
            app_secret,
            token_cache: Arc::new(Mutex::new(None)),
            chat_name_cache: Arc::new(Mutex::new(HashMap::new())),
            user_name_cache: Arc::new(Mutex::new(HashMap::new())),
        })
    }

    #[cfg(test)]
    pub(crate) fn with_base_url(base_url: String, app_id: String, app_secret: String) -> Self {
        let http = Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(15))
            .build()
            .expect("test reqwest client");
        Self {
            http,
            base_url,
            app_id,
            app_secret,
            token_cache: Arc::new(Mutex::new(None)),
            chat_name_cache: Arc::new(Mutex::new(HashMap::new())),
            user_name_cache: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub async fn tenant_access_token(&self) -> Result<String> {
        {
            let guard = self.token_cache.lock().await;
            if let Some(cached) = guard.as_ref()
                && Instant::now() < cached.expires_at
            {
                return Ok(cached.token.clone());
            }
        }
        let url = format!(
            "{}/open-apis/auth/v3/tenant_access_token/internal",
            self.base_url
        );
        let resp = self
            .http
            .post(&url)
            .json(&json!({
                "app_id": self.app_id,
                "app_secret": self.app_secret,
            }))
            .send()
            .await
            .map_err(|error| Error::Invalid(format!("获取飞书 token 网络失败：{error}")))?;
        let status = resp.status();
        let body: Value = resp
            .json()
            .await
            .map_err(|error| Error::Invalid(format!("解析飞书 token 响应失败：{error}")))?;
        let code = body.get("code").and_then(Value::as_i64).unwrap_or(-1);
        if !status.is_success() || code != 0 {
            let msg = body
                .get("msg")
                .and_then(Value::as_str)
                .unwrap_or("未知错误");
            return Err(Error::Invalid(format!("飞书鉴权失败 (code={code}): {msg}")));
        }
        let token = body
            .get("tenant_access_token")
            .and_then(Value::as_str)
            .filter(|value| !value.is_empty())
            .ok_or_else(|| Error::Invalid("飞书响应缺少 tenant_access_token".into()))?
            .to_owned();
        let expire_secs = body
            .get("expire")
            .and_then(Value::as_u64)
            .unwrap_or(7200)
            .saturating_sub(180)
            .max(60);
        let mut guard = self.token_cache.lock().await;
        *guard = Some(CachedTenantToken {
            token: token.clone(),
            expires_at: Instant::now() + Duration::from_secs(expire_secs),
        });
        Ok(token)
    }

    async fn invalidate_token(&self) {
        let mut guard = self.token_cache.lock().await;
        *guard = None;
    }

    async fn send_authed_json(
        &self,
        method: reqwest::Method,
        url: &str,
        payload: Option<&Value>,
        timeout_override: Option<Duration>,
    ) -> Result<Value> {
        for attempt in 0..2 {
            let token = self.tenant_access_token().await?;
            let mut req = self.http.request(method.clone(), url).bearer_auth(token);
            if let Some(t) = timeout_override {
                req = req.timeout(t);
            }
            if let Some(body) = payload {
                req = req.json(body);
            }
            let resp = req
                .send()
                .await
                .map_err(|error| Error::Invalid(format!("飞书请求失败：{error}")))?;
            let status = resp.status();
            let body: Value = resp
                .json()
                .await
                .map_err(|error| Error::Invalid(format!("解析飞书响应失败：{error}")))?;
            let code = body.get("code").and_then(Value::as_i64).unwrap_or(-1);
            let token_expired =
                status == reqwest::StatusCode::UNAUTHORIZED || matches!(code, 99991663 | 99991664);
            if token_expired && attempt == 0 {
                eprintln!(
                    "[prospero][feishu] token expired (status={status}, code={code}), refreshing"
                );
                self.invalidate_token().await;
                continue;
            }
            if !status.is_success() || code != 0 {
                let msg = body
                    .get("msg")
                    .and_then(Value::as_str)
                    .unwrap_or("未知飞书错误");
                return Err(Error::Invalid(format!(
                    "飞书接口失败 (http={}, code={code}): {msg}",
                    status.as_u16()
                )));
            }
            return Ok(body);
        }
        Err(Error::Invalid("飞书请求鉴权重试失败".into()))
    }

    pub async fn bot_info(&self) -> Result<(Option<String>, Option<String>)> {
        let url = format!("{}/open-apis/bot/v3/info", self.base_url);
        let body = self
            .send_authed_json(reqwest::Method::GET, &url, None, None)
            .await?;
        let bot = body.get("bot").unwrap_or(&Value::Null);
        let app_name = bot
            .get("app_name")
            .and_then(Value::as_str)
            .map(str::to_owned);
        let open_id = bot
            .get("open_id")
            .and_then(Value::as_str)
            .map(str::to_owned);
        Ok((app_name, open_id))
    }

    pub async fn chat_name(&self, chat_id: &str) -> Option<String> {
        cached_name_lookup(&self.chat_name_cache, chat_id, || {
            self.fetch_chat_name(chat_id.trim())
        })
        .await
    }

    async fn fetch_chat_name(&self, chat_id: &str) -> Option<String> {
        let url = format!("{}/open-apis/im/v1/chats/{chat_id}", self.base_url);
        let body = self
            .send_authed_json(reqwest::Method::GET, &url, None, None)
            .await
            .ok()?;
        body.pointer("/data/name")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|name| !name.is_empty())
            .map(str::to_owned)
    }

    pub async fn user_name(&self, user_id: &str) -> Option<String> {
        cached_name_lookup(&self.user_name_cache, user_id, || {
            self.fetch_user_name(user_id.trim())
        })
        .await
    }

    async fn fetch_user_name(&self, user_id: &str) -> Option<String> {
        let id_type = if user_id.starts_with("on_") {
            "union_id"
        } else if user_id.starts_with("ou_") {
            "open_id"
        } else {
            "user_id"
        };
        let url = format!(
            "{}/open-apis/contact/v3/users/{user_id}?user_id_type={id_type}",
            self.base_url
        );
        let body = self
            .send_authed_json(reqwest::Method::GET, &url, None, None)
            .await
            .ok()?;
        for pointer in [
            "/data/user/name",
            "/data/user/nickname",
            "/data/user/en_name",
        ] {
            if let Some(name) = body
                .pointer(pointer)
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|value| !value.is_empty())
            {
                return Some(name.to_owned());
            }
        }
        None
    }

    async fn fetch_quoted_message(&self, message_id: &str) -> Option<FeishuQuotedMessage> {
        let clean = message_id.trim();
        if !is_safe_feishu_path_segment(clean) {
            return None;
        }
        let url = format!("{}/open-apis/im/v1/messages/{clean}", self.base_url);
        let body = match self
            .send_authed_json(
                reqwest::Method::GET,
                &url,
                None,
                Some(Duration::from_secs(5)),
            )
            .await
        {
            Ok(body) => body,
            Err(error) => {
                eprintln!("[prospero][feishu] fetch quoted message {clean} failed: {error}");
                return None;
            }
        };
        let item = body.pointer("/data/items/0")?;
        let item_message_id = item
            .get("message_id")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|id| is_safe_feishu_path_segment(id))
            .unwrap_or(clean)
            .to_owned();
        let msg_type = item
            .get("msg_type")
            .and_then(Value::as_str)
            .unwrap_or("text");
        let raw_content = item
            .pointer("/body/content")
            .and_then(Value::as_str)
            .unwrap_or("");
        let extracted = extract_message_content(msg_type, raw_content);
        let trimmed = extracted.text.trim();
        let text = if trimmed.is_empty() {
            None
        } else {
            Some(trimmed.chars().take(600).collect())
        };
        if text.is_none() && extracted.image_keys.is_empty() {
            return None;
        }
        Some(FeishuQuotedMessage {
            message_id: item_message_id,
            text,
            image_keys: extracted.image_keys,
        })
    }

    async fn download_message_image(
        &self,
        message_id: &str,
        image_key: &str,
    ) -> Result<AttachmentInput> {
        let clean_msg = message_id.trim();
        let clean_key = image_key.trim();
        if !is_safe_feishu_path_segment(clean_msg) || !is_safe_feishu_path_segment(clean_key) {
            return Err(Error::Invalid("飞书图片标识无效".into()));
        }
        let url = format!(
            "{}/open-apis/im/v1/messages/{clean_msg}/resources/{clean_key}?type=image",
            self.base_url
        );
        for attempt in 0..2 {
            let token = self.tenant_access_token().await?;
            let mut resp = self
                .http
                .get(&url)
                .bearer_auth(token)
                .timeout(FEISHU_RESOURCE_TIMEOUT)
                .send()
                .await
                .map_err(|error| Error::Invalid(format!("下载飞书图片失败：{error}")))?;
            let status = resp.status();
            let content_type = resp
                .headers()
                .get(reqwest::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .unwrap_or("")
                .to_ascii_lowercase();
            let is_json_error = content_type.contains("application/json") || !status.is_success();
            if is_json_error {
                let raw = resp
                    .text()
                    .await
                    .unwrap_or_else(|_| format!("HTTP {}", status.as_u16()));
                let parsed = serde_json::from_str::<Value>(&raw).ok();
                let code = parsed
                    .as_ref()
                    .and_then(|v| v.get("code"))
                    .and_then(Value::as_i64)
                    .unwrap_or(-1);
                let token_expired = status == reqwest::StatusCode::UNAUTHORIZED
                    || matches!(code, 99991663 | 99991664);
                if token_expired && attempt == 0 {
                    eprintln!(
                        "[prospero][feishu] resource download token expired (status={status}, code={code}), refreshing"
                    );
                    self.invalidate_token().await;
                    continue;
                }
                let msg = parsed
                    .as_ref()
                    .and_then(|v| v.get("msg"))
                    .and_then(Value::as_str)
                    .unwrap_or_else(|| raw.trim());
                if status == reqwest::StatusCode::FORBIDDEN || matches!(code, 99991672 | 99991668) {
                    return Err(Error::Invalid(format!(
                        "缺少读取消息图片权限（请确认飞书应用已开通 im:resource / im:message:readonly 权限，code={code}）：{msg}"
                    )));
                }
                return Err(Error::Invalid(format!(
                    "获取飞书图片失败 (http={}, code={code}): {msg}",
                    status.as_u16()
                )));
            }

            if let Some(len) = resp.content_length()
                && len as usize > MAX_FEISHU_IMAGE_BYTES
            {
                return Err(Error::Invalid("图片体积超过 6 MiB 上限".into()));
            }
            let mut bytes = Vec::new();
            while let Some(chunk) = resp
                .chunk()
                .await
                .map_err(|error| Error::Invalid(format!("读取飞书图片数据流失败：{error}")))?
            {
                if bytes.len().saturating_add(chunk.len()) > MAX_FEISHU_IMAGE_BYTES {
                    return Err(Error::Invalid("图片体积超过 6 MiB 上限".into()));
                }
                bytes.extend_from_slice(&chunk);
            }
            let Some(mime) = image_mime(&bytes) else {
                return Err(Error::Invalid(
                    "暂仅支持 PNG / JPEG / GIF / WebP 格式图片".into(),
                ));
            };
            let ext = match mime {
                "image/png" => "png",
                "image/jpeg" => "jpg",
                "image/gif" => "gif",
                "image/webp" => "webp",
                _ => "img",
            };
            let data_b64 = STANDARD.encode(&bytes);
            let name = format!("feishu-{clean_key}.{ext}")
                .chars()
                .take(120)
                .collect::<String>();
            return Ok(AttachmentInput {
                mime_type: mime.to_owned(),
                data_b64,
                name: Some(name),
            });
        }
        Err(Error::Invalid("下载飞书图片鉴权重试失败".into()))
    }

    async fn fetch_ws_endpoint(&self) -> Result<(String, EndpointClientConfig)> {
        let url = format!("{}/callback/ws/endpoint", self.base_url);
        let resp = self
            .http
            .post(&url)
            .header("locale", "zh")
            .json(&json!({
                "AppID": self.app_id,
                "AppSecret": self.app_secret,
            }))
            .send()
            .await
            .map_err(|error| Error::Invalid(format!("请求飞书长连接地址失败：{error}")))?;
        let status = resp.status();
        let parsed: EndpointResponse = resp
            .json()
            .await
            .map_err(|error| Error::Invalid(format!("解析飞书长连接地址失败：{error}")))?;
        if !status.is_success() || parsed.code != 0 {
            return Err(Error::Invalid(format!(
                "飞书长连接握手失败 (code={}): {}",
                parsed.code, parsed.msg
            )));
        }
        let data = parsed
            .data
            .ok_or_else(|| Error::Invalid("飞书长连接响应缺少 data".into()))?;
        if data.url.trim().is_empty() {
            return Err(Error::Invalid("飞书长连接响应缺少 URL".into()));
        }
        Ok((data.url, data.client_config.unwrap_or_default()))
    }

    pub async fn reply_card(
        &self,
        message_id: &str,
        card: &Value,
        reply_in_thread: bool,
    ) -> Result<String> {
        let url = format!(
            "{}/open-apis/im/v1/messages/{message_id}/reply",
            self.base_url
        );
        let mut payload = json!({
            "msg_type": "interactive",
            "content": card.to_string(),
        });
        if reply_in_thread && let Some(obj) = payload.as_object_mut() {
            obj.insert("reply_in_thread".into(), json!(true));
        }
        let body = self
            .send_authed_json(reqwest::Method::POST, &url, Some(&payload), None)
            .await?;
        Ok(body
            .pointer("/data/message_id")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned())
    }

    pub async fn patch_card(&self, message_id: &str, card: &Value) -> Result<()> {
        if message_id.is_empty() {
            return Ok(());
        }
        let url = format!("{}/open-apis/im/v1/messages/{message_id}", self.base_url);
        let payload = json!({ "content": card.to_string() });
        let _ = self
            .send_authed_json(reqwest::Method::PATCH, &url, Some(&payload), None)
            .await?;
        Ok(())
    }

    pub async fn send_card_to_chat(&self, chat_id: &str, card: &Value) -> Result<String> {
        let clean_chat = chat_id.trim();
        if clean_chat.is_empty() {
            return Err(Error::Invalid("飞书群聊/会话 ID 不能为空".into()));
        }
        let url = format!(
            "{}/open-apis/im/v1/messages?receive_id_type=chat_id",
            self.base_url
        );
        let payload = build_chat_card_message_payload(clean_chat, card);
        let body = self
            .send_authed_json(reqwest::Method::POST, &url, Some(&payload), None)
            .await?;
        Ok(body
            .pointer("/data/message_id")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned())
    }

    pub async fn reply_text(
        &self,
        message_id: &str,
        text: &str,
        reply_in_thread: bool,
    ) -> Result<String> {
        let url = format!(
            "{}/open-apis/im/v1/messages/{message_id}/reply",
            self.base_url
        );
        let mut payload = json!({
            "msg_type": "text",
            "content": json!({ "text": text }).to_string(),
        });
        if reply_in_thread && let Some(obj) = payload.as_object_mut() {
            obj.insert("reply_in_thread".into(), json!(true));
        }
        let body = self
            .send_authed_json(reqwest::Method::POST, &url, Some(&payload), None)
            .await?;
        Ok(body
            .pointer("/data/message_id")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned())
    }
}

pub async fn probe_feishu(
    domain: FeishuDomain,
    app_id: String,
    app_secret: String,
) -> BotFeishuProbeResult {
    let client = match FeishuApiClient::new(domain, app_id, app_secret) {
        Ok(client) => client,
        Err(error) => {
            return BotFeishuProbeResult {
                ok: false,
                bot_name: None,
                bot_open_id: None,
                ws_ready: false,
                message: error.to_string(),
            };
        }
    };
    if let Err(error) = client.tenant_access_token().await {
        return BotFeishuProbeResult {
            ok: false,
            bot_name: None,
            bot_open_id: None,
            ws_ready: false,
            message: error.to_string(),
        };
    }
    let (bot_name, bot_open_id) = client.bot_info().await.unwrap_or((None, None));
    match client.fetch_ws_endpoint().await {
        Ok(_) => BotFeishuProbeResult {
            ok: true,
            bot_name: bot_name.clone(),
            bot_open_id,
            ws_ready: true,
            message: match bot_name {
                Some(name) => format!("连接验证通过：已识别机器人「{name}」，长连接可用"),
                None => "连接验证通过：飞书凭据与长连接网关均可用".into(),
            },
        },
        Err(error) => BotFeishuProbeResult {
            ok: false,
            bot_name,
            bot_open_id,
            ws_ready: false,
            message: format!(
                "凭据有效，但长连接端点校验失败（请确认已在飞书开放平台开启「使用长连接接收事件」并订阅 im.message.receive_v1）：{error}"
            ),
        },
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedFeishuMessage {
    pub event_id: String,
    pub message_id: String,
    pub chat_id: String,
    pub chat_type: String,
    pub root_id: Option<String>,
    pub parent_id: Option<String>,
    pub sender_open_id: Option<String>,
    pub text: String,
    pub image_keys: Vec<String>,
    pub mentioned_bot: bool,
    pub is_unsupported_media: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FeishuQuotedMessage {
    message_id: String,
    text: Option<String>,
    image_keys: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FeishuImageRef {
    message_id: String,
    image_key: String,
    is_quoted: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
struct ExtractedMessageContent {
    text: String,
    image_keys: Vec<String>,
    is_unsupported_media: bool,
}

fn is_safe_feishu_path_segment(value: &str) -> bool {
    let trimmed = value.trim();
    !trimmed.is_empty()
        && trimmed.len() <= 256
        && !trimmed.contains("..")
        && trimmed
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.'))
}

fn push_unique_image_key(keys: &mut Vec<String>, raw: Option<&str>) {
    if let Some(key) = raw.map(str::trim).filter(|k| !k.is_empty())
        && !keys.iter().any(|existing| existing == key)
    {
        keys.push(key.to_owned());
    }
}

#[derive(Debug, Deserialize)]
struct FeishuEnvelope<'a> {
    #[serde(default)]
    schema: &'a str,
    #[serde(default)]
    header: Option<FeishuEnvelopeHeader>,
    #[serde(default)]
    event: Option<Value>,
}

#[derive(Debug, Deserialize)]
struct FeishuEnvelopeHeader {
    #[serde(default)]
    event_id: String,
    #[serde(default)]
    event_type: String,
}

#[derive(Debug, Deserialize)]
struct FeishuMention {
    #[serde(default)]
    key: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    id: Option<FeishuMentionId>,
}

#[derive(Debug, Default, Deserialize)]
struct FeishuMentionId {
    #[serde(default)]
    open_id: Option<String>,
}

#[allow(dead_code)]
pub(crate) fn parse_receive_event(
    payload: &[u8],
    bot_open_id: Option<&str>,
) -> Option<ParsedFeishuMessage> {
    parse_receive_event_with_name(payload, bot_open_id, None)
}

pub(crate) fn parse_receive_event_with_name(
    payload: &[u8],
    bot_open_id: Option<&str>,
    bot_name: Option<&str>,
) -> Option<ParsedFeishuMessage> {
    let envelope: FeishuEnvelope<'_> = serde_json::from_slice(payload).ok()?;
    if !envelope.schema.is_empty() && envelope.schema != "2.0" {
        return None;
    }
    let header = envelope.header?;
    if header.event_type != "im.message.receive_v1" {
        return None;
    }
    let event = envelope.event?;
    let sender_type = event
        .pointer("/sender/sender_type")
        .and_then(Value::as_str)
        .unwrap_or("");
    if sender_type != "user" {
        return None;
    }
    let sender_open_id = [
        "/sender/sender_id/open_id",
        "/sender/sender_id/user_id",
        "/sender/sender_id/union_id",
    ]
    .into_iter()
    .find_map(|pointer| {
        event
            .pointer(pointer)
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_owned)
    });
    let message = event.get("message")?;
    let message_id = message
        .get("message_id")
        .and_then(Value::as_str)?
        .trim()
        .to_owned();
    let chat_id = message
        .get("chat_id")
        .and_then(Value::as_str)?
        .trim()
        .to_owned();
    if message_id.is_empty() || chat_id.is_empty() {
        return None;
    }
    let chat_type = message
        .get("chat_type")
        .and_then(Value::as_str)
        .unwrap_or("p2p")
        .to_owned();
    let root_id = message
        .get("root_id")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned);
    let parent_id = message
        .get("parent_id")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned);
    let message_type = message
        .get("message_type")
        .and_then(Value::as_str)
        .unwrap_or("");
    let raw_content = message.get("content").and_then(Value::as_str).unwrap_or("");
    let mentions: Vec<FeishuMention> = message
        .get("mentions")
        .and_then(|value| serde_json::from_value(value.clone()).ok())
        .unwrap_or_default();

    let mentioned_bot = match bot_open_id.filter(|id| !id.is_empty()) {
        Some(open_id) => mentions.iter().any(|mention| {
            let mention_open_id = mention.id.as_ref().and_then(|id| id.open_id.as_deref());
            mention_open_id == Some(open_id)
                || (mention_open_id.is_none()
                    && bot_name
                        .map(str::trim)
                        .filter(|n| !n.is_empty())
                        .is_some_and(|n| mention.name.trim() == n))
        }),
        None => !mentions.is_empty(),
    };

    let extracted = extract_message_content(message_type, raw_content);
    let text = strip_bot_mentions(&extracted.text, &mentions, bot_open_id, bot_name);

    Some(ParsedFeishuMessage {
        event_id: header.event_id,
        message_id,
        chat_id,
        chat_type,
        root_id,
        parent_id,
        sender_open_id,
        text,
        image_keys: extracted.image_keys,
        mentioned_bot,
        is_unsupported_media: extracted.is_unsupported_media,
    })
}

fn extract_message_content(message_type: &str, raw_content: &str) -> ExtractedMessageContent {
    let parsed: Value = match serde_json::from_str(raw_content) {
        Ok(value) => value,
        Err(_) => {
            return ExtractedMessageContent {
                text: raw_content.trim().to_owned(),
                image_keys: Vec::new(),
                is_unsupported_media: false,
            };
        }
    };
    match message_type {
        "text" => ExtractedMessageContent {
            text: parsed
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .to_owned(),
            image_keys: Vec::new(),
            is_unsupported_media: false,
        },
        "image" => {
            let mut image_keys = Vec::new();
            push_unique_image_key(
                &mut image_keys,
                parsed.get("image_key").and_then(Value::as_str),
            );
            let is_unsupported_media = image_keys.is_empty();
            ExtractedMessageContent {
                text: String::new(),
                image_keys,
                is_unsupported_media,
            }
        }
        "post" => {
            let (text, image_keys) = extract_post_content(&parsed);
            ExtractedMessageContent {
                text,
                image_keys,
                is_unsupported_media: false,
            }
        }
        _ => {
            if let Some(text) = parsed
                .get("text")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|t| !t.is_empty())
            {
                ExtractedMessageContent {
                    text: text.to_owned(),
                    image_keys: Vec::new(),
                    is_unsupported_media: false,
                }
            } else {
                ExtractedMessageContent {
                    text: String::new(),
                    image_keys: Vec::new(),
                    is_unsupported_media: true,
                }
            }
        }
    }
}

fn extract_post_content(value: &Value) -> (String, Vec<String>) {
    let post = if value.get("content").is_some() {
        value
    } else if let Some(obj) = value.as_object() {
        obj.get("zh_cn")
            .filter(|candidate| candidate.get("content").is_some())
            .or_else(|| {
                obj.values()
                    .find(|candidate| candidate.get("content").is_some())
            })
            .unwrap_or(value)
    } else {
        value
    };
    let mut lines = Vec::new();
    let mut image_keys = Vec::new();
    if let Some(title) = post
        .get("title")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|title| !title.is_empty())
    {
        lines.push(title.to_owned());
    }
    if let Some(paragraphs) = post.get("content").and_then(Value::as_array) {
        for paragraph in paragraphs {
            let Some(elements) = paragraph.as_array() else {
                continue;
            };
            let mut line = String::new();
            for item in elements {
                let tag = item.get("tag").and_then(Value::as_str).unwrap_or("");
                match tag {
                    "text" => {
                        if let Some(t) = item.get("text").and_then(Value::as_str) {
                            line.push_str(t);
                        }
                    }
                    "a" => {
                        let text = item
                            .get("text")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .trim();
                        let href = item
                            .get("href")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .trim();
                        if !href.is_empty() && !text.is_empty() && text != href {
                            line.push_str(&format!("[{text}]({href})"));
                        } else if !text.is_empty() {
                            line.push_str(text);
                        } else if !href.is_empty() {
                            line.push_str(href);
                        }
                    }
                    "at" => {
                        let name = item.get("user_name").and_then(Value::as_str).unwrap_or("");
                        if !name.is_empty() {
                            line.push('@');
                            line.push_str(name);
                            line.push(' ');
                        }
                    }
                    "md" => {
                        if let Some(t) = item.get("text").and_then(Value::as_str) {
                            line.push_str(t);
                        }
                    }
                    "img" => {
                        push_unique_image_key(
                            &mut image_keys,
                            item.get("image_key").and_then(Value::as_str),
                        );
                    }
                    _ => {}
                }
            }
            if !line.trim().is_empty() {
                lines.push(line.trim_end().to_owned());
            }
        }
    }
    (lines.join("\n"), image_keys)
}

fn select_image_refs(
    current_message_id: &str,
    current_keys: &[String],
    quoted: Option<&FeishuQuotedMessage>,
    max_images: usize,
) -> (Vec<FeishuImageRef>, usize) {
    let mut current_refs = Vec::new();
    let mut quoted_refs = Vec::new();
    let mut seen: HashSet<(String, String)> = HashSet::new();
    let mut total_candidates = 0usize;

    for key in current_keys {
        if seen.insert((current_message_id.to_owned(), key.clone())) {
            total_candidates += 1;
            if current_refs.len() < max_images {
                current_refs.push(FeishuImageRef {
                    message_id: current_message_id.to_owned(),
                    image_key: key.clone(),
                    is_quoted: false,
                });
            }
        }
    }

    if let Some(quoted_msg) = quoted {
        for key in &quoted_msg.image_keys {
            if seen.insert((quoted_msg.message_id.clone(), key.clone())) {
                total_candidates += 1;
                if current_refs.len() + quoted_refs.len() < max_images {
                    quoted_refs.push(FeishuImageRef {
                        message_id: quoted_msg.message_id.clone(),
                        image_key: key.clone(),
                        is_quoted: true,
                    });
                }
            }
        }
    }

    // Put quoted reference images first so attachment order matches [引用消息] context above user text.
    let mut selected = quoted_refs;
    selected.extend(current_refs);
    let skipped = total_candidates.saturating_sub(selected.len());
    (selected, skipped)
}

fn compose_feishu_prompt(
    user_text: &str,
    quoted_text: Option<&str>,
    quoted_images_loaded: usize,
    current_images_loaded: usize,
    image_error: Option<&str>,
    skipped_images: usize,
) -> String {
    let mut sections = Vec::new();
    let clean_quoted = quoted_text.map(str::trim).filter(|s| !s.is_empty());
    if clean_quoted.is_some() || quoted_images_loaded > 0 {
        let mut quote_block = String::new();
        if let Some(qt) = clean_quoted {
            quote_block.push_str(&format!("[引用消息]: {qt}"));
        } else {
            quote_block.push_str("[引用消息]:");
        }
        if quoted_images_loaded > 0 {
            if clean_quoted.is_some() {
                quote_block.push('\n');
            } else {
                quote_block.push(' ');
            }
            quote_block.push_str(&format!(
                "（引用消息包含 {quoted_images_loaded} 张图片，已作为附件提供）"
            ));
        }
        sections.push(quote_block);
    }

    let trimmed_user = user_text.trim();
    if !trimmed_user.is_empty() {
        sections.push(trimmed_user.to_owned());
    } else if quoted_images_loaded > 0 || current_images_loaded > 0 {
        sections.push("请查看并分析发送的图片。".to_owned());
    }

    let mut notes = Vec::new();
    if let Some(err) = image_error.map(str::trim).filter(|s| !s.is_empty()) {
        notes.push(format!("图片拉取提示：{err}"));
    }
    if skipped_images > 0 {
        notes.push(format!(
            "另有 {skipped_images} 张图片超出单轮 {MAX_FEISHU_IMAGES} 张上限未附带"
        ));
    }
    if !notes.is_empty() {
        sections.push(format!("[系统提示]: {}", notes.join("；")));
    }

    sections.join("\n\n")
}

fn strip_bot_mentions(
    text: &str,
    mentions: &[FeishuMention],
    bot_open_id: Option<&str>,
    bot_name: Option<&str>,
) -> String {
    let mut out = text.to_owned();
    let mut stripped_names: Vec<String> = Vec::new();
    for mention in mentions {
        let open_id = mention.id.as_ref().and_then(|id| id.open_id.as_deref());
        let is_bot = match bot_open_id.filter(|id| !id.is_empty()) {
            Some(target_open_id) => open_id == Some(target_open_id),
            None => mentions.len() == 1,
        };
        if is_bot {
            if !mention.key.is_empty() {
                out = out.replace(&mention.key, "");
            }
            if !mention.name.is_empty() {
                stripped_names.push(mention.name.clone());
            }
        } else if !mention.key.is_empty() && !mention.name.is_empty() {
            out = out.replace(&mention.key, &format!("@{}", mention.name));
        }
    }
    if let Some(name) = bot_name.map(str::trim).filter(|n| !n.is_empty()) {
        stripped_names.push(name.to_owned());
    }
    for name in stripped_names {
        let at_tag = format!("@{name}");
        out = out.replace(&format!("{at_tag} "), "");
        out = out.replace(&at_tag, "");
    }
    let cleaned_lines: Vec<&str> = out.lines().map(str::trim_end).collect();
    cleaned_lines.join("\n").trim().to_owned()
}

const MAX_TABLES_PER_CARD: usize = 5;

pub(crate) fn build_chat_card_message_payload(chat_id: &str, card: &Value) -> Value {
    json!({
        "receive_id": chat_id,
        "msg_type": "interactive",
        "content": card.to_string(),
    })
}

pub(crate) fn build_card_json(title: &str, body_markdown: &str, footer: Option<&str>) -> Value {
    let truncated = truncate_chars(body_markdown, MAX_CARD_CHARS);
    let content = if truncated.trim().is_empty() {
        "…"
    } else {
        truncated.as_str()
    };
    let elements = markdown_to_card_elements(content);
    assemble_card_v2(title, elements, footer)
}

pub(crate) fn build_simple_markdown_card_json(
    title: &str,
    body_markdown: &str,
    footer: Option<&str>,
) -> Value {
    let truncated = truncate_chars(body_markdown, MAX_CARD_CHARS);
    let content = if truncated.trim().is_empty() {
        "…"
    } else {
        truncated.as_str()
    };
    assemble_card_v2(
        title,
        vec![json!({
            "tag": "markdown",
            "content": content,
        })],
        footer,
    )
}

fn assemble_card_v2(title: &str, mut elements: Vec<Value>, footer: Option<&str>) -> Value {
    if elements.is_empty() {
        elements.push(json!({
            "tag": "markdown",
            "content": "…",
        }));
    }
    if let Some(footer) = footer.map(str::trim).filter(|text| !text.is_empty()) {
        elements.push(json!({ "tag": "hr" }));
        elements.push(json!({
            "tag": "markdown",
            "text_size": "notation",
            "content": format!("<font color='grey'>{}</font>", escape_markdown_html(footer)),
        }));
    }
    json!({
        "schema": "2.0",
        "config": {
            "width_mode": "fill",
            "update_multi": true,
        },
        "header": {
            "title": {
                "tag": "plain_text",
                "content": title,
            }
        },
        "body": {
            "elements": elements,
        },
    })
}

fn escape_markdown_html(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn markdown_to_card_elements(markdown: &str) -> Vec<Value> {
    let lines: Vec<&str> = markdown.lines().collect();
    let mut elements: Vec<Value> = Vec::new();
    let mut text_buf: Vec<&str> = Vec::new();
    let mut table_count = 0usize;
    let mut fence: Option<char> = None;
    let mut idx = 0usize;

    while idx < lines.len() {
        let line = lines[idx];
        let trimmed = line.trim_start();
        if let Some(marker) = fence {
            text_buf.push(line);
            if trimmed.starts_with(&marker.to_string().repeat(3)) {
                fence = None;
            }
            idx += 1;
            continue;
        }
        if trimmed.starts_with("```") {
            fence = Some('`');
            text_buf.push(line);
            idx += 1;
            continue;
        }
        if trimmed.starts_with("~~~") {
            fence = Some('~');
            text_buf.push(line);
            idx += 1;
            continue;
        }

        if let Some((table, next_idx)) = parse_gfm_table(&lines, idx) {
            flush_markdown_buffer(&mut elements, &mut text_buf);
            if table_count < MAX_TABLES_PER_CARD {
                elements.push(table.into_card_element());
                table_count += 1;
            } else {
                elements.push(json!({
                    "tag": "markdown",
                    "content": table.to_fallback_markdown(),
                }));
            }
            idx = next_idx;
            continue;
        }

        text_buf.push(line);
        idx += 1;
    }

    flush_markdown_buffer(&mut elements, &mut text_buf);
    elements
}

fn flush_markdown_buffer(elements: &mut Vec<Value>, buf: &mut Vec<&str>) {
    if buf.is_empty() {
        return;
    }
    let chunk = buf.join("\n");
    buf.clear();
    let trimmed = chunk.trim();
    if !trimmed.is_empty() {
        elements.push(json!({
            "tag": "markdown",
            "content": trimmed,
        }));
    }
}

struct ParsedTable {
    headers: Vec<String>,
    alignments: Vec<&'static str>,
    rows: Vec<Vec<String>>,
}

impl ParsedTable {
    fn into_card_element(self) -> Value {
        let col_count = self.headers.len();
        let columns: Vec<Value> = self
            .headers
            .iter()
            .enumerate()
            .map(|(i, header)| {
                let display_name = if header.trim().is_empty() {
                    " ".to_owned()
                } else {
                    header.trim().to_owned()
                };
                let align = self.alignments.get(i).copied().unwrap_or("left");
                json!({
                    "name": format!("c{i}"),
                    "display_name": display_name,
                    "width": "auto",
                    "data_type": "lark_md",
                    "horizontal_align": align,
                })
            })
            .collect();

        let page_size = self.rows.len().clamp(1, 10);
        let rows: Vec<Value> = self
            .rows
            .into_iter()
            .map(|row| {
                let mut obj = serde_json::Map::with_capacity(col_count);
                for i in 0..col_count {
                    let cell = row.get(i).cloned().unwrap_or_default();
                    obj.insert(format!("c{i}"), Value::String(cell));
                }
                Value::Object(obj)
            })
            .collect();

        json!({
            "tag": "table",
            "page_size": page_size,
            "row_height": "auto",
            "header_style": {
                "text_align": "left",
                "text_size": "normal",
                "background_style": "grey",
                "bold": true,
            },
            "columns": columns,
            "rows": rows,
        })
    }

    fn to_fallback_markdown(&self) -> String {
        self.rows
            .iter()
            .map(|row| {
                let pairs: Vec<String> = self
                    .headers
                    .iter()
                    .enumerate()
                    .filter_map(|(i, header)| {
                        let val = row.get(i).map(String::as_str).unwrap_or("").trim();
                        if val.is_empty() {
                            return None;
                        }
                        let key = header.trim();
                        if key.is_empty() {
                            Some(val.to_owned())
                        } else {
                            Some(format!("**{key}**: {val}"))
                        }
                    })
                    .collect();
                format!("- {}", pairs.join(" · "))
            })
            .collect::<Vec<_>>()
            .join("\n")
    }
}

fn parse_gfm_table(lines: &[&str], start: usize) -> Option<(ParsedTable, usize)> {
    if start + 2 >= lines.len() {
        return None;
    }
    let header_line = lines[start].trim();
    let sep_line = lines[start + 1].trim();
    if !header_line.contains('|') || !sep_line.contains('|') {
        return None;
    }
    let headers = split_pipe_cells(header_line)?;
    let alignments = parse_table_alignments(sep_line, headers.len())?;

    let mut rows: Vec<Vec<String>> = Vec::new();
    let mut cursor = start + 2;
    while cursor < lines.len() {
        let candidate = lines[cursor].trim();
        if candidate.is_empty() || !candidate.contains('|') {
            break;
        }
        // Stop before a new separator line if another table immediately follows without blank line.
        if cursor + 1 < lines.len()
            && parse_table_alignments(
                lines[cursor + 1].trim(),
                split_pipe_cells(candidate).map(|c| c.len()).unwrap_or(0),
            )
            .is_some()
        {
            break;
        }
        let Some(mut cells) = split_pipe_cells(candidate) else {
            break;
        };
        cells.resize(headers.len(), String::new());
        rows.push(cells);
        cursor += 1;
    }

    if rows.is_empty() {
        return None;
    }

    Some((
        ParsedTable {
            headers,
            alignments,
            rows,
        },
        cursor,
    ))
}

fn split_pipe_cells(line: &str) -> Option<Vec<String>> {
    let trimmed = line.trim();
    if !trimmed.contains('|') {
        return None;
    }
    let stripped = trimmed.strip_prefix('|').unwrap_or(trimmed);
    let stripped = stripped.strip_suffix('|').unwrap_or(stripped);

    let mut cells = Vec::new();
    let mut current = String::new();
    let mut escaped = false;
    for ch in stripped.chars() {
        if escaped {
            current.push(ch);
            escaped = false;
            continue;
        }
        if ch == '\\' {
            escaped = true;
            continue;
        }
        if ch == '|' {
            cells.push(current.trim().to_owned());
            current.clear();
        } else {
            current.push(ch);
        }
    }
    if escaped {
        current.push('\\');
    }
    cells.push(current.trim().to_owned());
    if cells.is_empty() { None } else { Some(cells) }
}

fn parse_table_alignments(line: &str, expected_cols: usize) -> Option<Vec<&'static str>> {
    if expected_cols == 0 {
        return None;
    }
    let cells = split_pipe_cells(line)?;
    if cells.len() != expected_cols {
        return None;
    }
    let mut aligns = Vec::with_capacity(expected_cols);
    for cell in cells {
        let c = cell.trim();
        let left = c.starts_with(':');
        let right = c.ends_with(':');
        let inner = c.trim_start_matches(':').trim_end_matches(':');
        if inner.is_empty() || !inner.chars().all(|ch| ch == '-') {
            return None;
        }
        let align = match (left, right) {
            (true, true) => "center",
            (false, true) => "right",
            _ => "left",
        };
        aligns.push(align);
    }
    Some(aligns)
}

fn truncate_chars(text: &str, max_chars: usize) -> String {
    let count = text.chars().count();
    if count <= max_chars {
        return text.to_owned();
    }
    let mut out: String = text.chars().take(max_chars.saturating_sub(24)).collect();
    out.push_str("\n\n...(内容已截断，完整记录可在 Prospero 桌面端查看)");
    out
}

fn split_markdown_chunks(text: &str, max_chars: usize) -> Vec<String> {
    if text.chars().count() <= max_chars {
        return vec![text.to_owned()];
    }
    let mut chunks = Vec::new();
    let mut current = String::new();
    let mut current_chars = 0usize;
    let mut in_fence = false;
    let mut fence_lang = String::new();

    for line in text.split('\n') {
        let line_chars = line.chars().count() + 1;
        if current_chars > 0 && current_chars + line_chars > max_chars && chunks.len() < 3 {
            if in_fence {
                current.push_str("\n```");
            }
            chunks.push(current.trim_end().to_owned());
            current = if in_fence {
                format!("```{fence_lang}\n")
            } else {
                String::new()
            };
            current_chars = current.chars().count();
        }
        if !current.is_empty() && !current.ends_with('\n') {
            current.push('\n');
        }
        current.push_str(line);
        current_chars += line_chars;
        let trimmed = line.trim_start();
        if let Some(after) = trimmed.strip_prefix("```") {
            if in_fence {
                in_fence = false;
                fence_lang.clear();
            } else {
                in_fence = true;
                fence_lang = after.trim().to_owned();
            }
        }
    }
    if !current.trim().is_empty() {
        chunks.push(current.trim_end().to_owned());
    }
    if chunks.is_empty() {
        vec![truncate_chars(text, max_chars)]
    } else {
        chunks
    }
}

#[derive(Default)]
struct DedupeCache {
    set: HashSet<String>,
    order: VecDeque<String>,
}

impl DedupeCache {
    fn insert_if_new(&mut self, key: String) -> bool {
        if key.is_empty() {
            return true;
        }
        if !self.set.insert(key.clone()) {
            return false;
        }
        self.order.push_back(key);
        while self.order.len() > MAX_SEEN_IDS {
            if let Some(oldest) = self.order.pop_front() {
                self.set.remove(&oldest);
            }
        }
        true
    }

    fn insert_event_and_message(&mut self, event_id: &str, message_id: &str) -> bool {
        let event_key = if event_id.trim().is_empty() {
            String::new()
        } else {
            format!("event:{}", event_id.trim())
        };
        let msg_key = if message_id.trim().is_empty() {
            String::new()
        } else {
            format!("msg:{}", message_id.trim())
        };
        let ev_ok = self.insert_if_new(event_key);
        let msg_ok = self.insert_if_new(msg_key);
        ev_ok && msg_ok
    }
}

pub fn spawn_worker(
    config: FeishuWorkerConfig,
    supervisor: BotsSupervisor,
    mut stop: watch::Receiver<bool>,
) {
    tokio::spawn(async move {
        run_worker(config, supervisor, &mut stop).await;
    });
}

async fn run_worker(
    config: FeishuWorkerConfig,
    supervisor: BotsSupervisor,
    stop: &mut watch::Receiver<bool>,
) {
    let api = match FeishuApiClient::new(
        config.domain,
        config.app_id.clone(),
        config.app_secret.clone(),
    ) {
        Ok(client) => client,
        Err(error) => {
            eprintln!(
                "[prospero][feishu][bot={}] init error: {error}",
                config.bot_id
            );
            supervisor
                .update_feishu_status_checked(
                    &config.bot_id,
                    config.worker_generation,
                    BotFeishuRuntimeStatus {
                        state: FeishuConnectionState::Error,
                        bot_name: None,
                        bot_open_id: None,
                        last_connected_at: None,
                        last_event_at: None,
                        last_error: Some(error.to_string()),
                        ..Default::default()
                    },
                )
                .await;
            return;
        }
    };

    let dedupe = Arc::new(Mutex::new(DedupeCache::default()));
    let chat_locks: Arc<Mutex<HashMap<String, Arc<Mutex<()>>>>> =
        Arc::new(Mutex::new(HashMap::new()));
    let mut resolved_name: Option<String> = None;
    let mut resolved_open_id: Option<String> = None;
    let mut attempt = 0u32;

    loop {
        if *stop.borrow() {
            break;
        }
        let state = if attempt == 0 {
            FeishuConnectionState::Connecting
        } else {
            FeishuConnectionState::Reconnecting
        };
        supervisor
            .update_feishu_status_checked(
                &config.bot_id,
                config.worker_generation,
                BotFeishuRuntimeStatus {
                    state,
                    bot_name: resolved_name.clone(),
                    bot_open_id: resolved_open_id.clone(),
                    last_connected_at: None,
                    last_event_at: None,
                    last_error: None,
                    ..Default::default()
                },
            )
            .await;

        if resolved_open_id.is_none() {
            tokio::select! {
                _ = stop.changed() => break,
                info_res = api.bot_info() => {
                    if let Ok((name, open_id)) = info_res {
                        resolved_name = name;
                        resolved_open_id = open_id;
                    }
                }
            }
        }

        let endpoint_result = tokio::select! {
            _ = stop.changed() => break,
            res = api.fetch_ws_endpoint() => res,
        };
        let (endpoint_url, client_config) = match endpoint_result {
            Ok(result) => result,
            Err(error) => {
                attempt = attempt.saturating_add(1);
                eprintln!(
                    "[prospero][feishu][bot={}] fetch_ws_endpoint failed (attempt={attempt}): {error}",
                    config.bot_id
                );
                supervisor
                    .update_feishu_status_checked(
                        &config.bot_id,
                        config.worker_generation,
                        BotFeishuRuntimeStatus {
                            state: FeishuConnectionState::Error,
                            bot_name: resolved_name.clone(),
                            bot_open_id: resolved_open_id.clone(),
                            last_connected_at: None,
                            last_event_at: None,
                            last_error: Some(error.to_string()),
                            ..Default::default()
                        },
                    )
                    .await;
                let backoff = reconnect_delay(attempt, None, None);
                tokio::select! {
                    _ = stop.changed() => break,
                    _ = tokio::time::sleep(backoff) => continue,
                }
            }
        };

        let service_id = parse_service_id(&endpoint_url);
        let ws_connect = tokio::select! {
            _ = stop.changed() => break,
            res = tokio::time::timeout(Duration::from_secs(15), tokio_tungstenite::connect_async(&endpoint_url)) => {
                match res {
                    Ok(inner) => inner.map_err(|e| e.to_string()),
                    Err(_) => Err("WebSocket 握手超时（15s）".to_owned()),
                }
            }
        };
        let (ws_stream, _) = match ws_connect {
            Ok(connected) => connected,
            Err(error) => {
                attempt = attempt.saturating_add(1);
                eprintln!(
                    "[prospero][feishu][bot={}] connect failed (attempt={attempt}): {error}",
                    config.bot_id
                );
                supervisor
                    .update_feishu_status_checked(
                        &config.bot_id,
                        config.worker_generation,
                        BotFeishuRuntimeStatus {
                            state: FeishuConnectionState::Error,
                            bot_name: resolved_name.clone(),
                            bot_open_id: resolved_open_id.clone(),
                            last_connected_at: None,
                            last_event_at: None,
                            last_error: Some(format!("WebSocket 连接失败：{error}")),
                            ..Default::default()
                        },
                    )
                    .await;
                let backoff = reconnect_delay(
                    attempt,
                    client_config.reconnect_interval,
                    client_config.reconnect_nonce,
                );
                tokio::select! {
                    _ = stop.changed() => break,
                    _ = tokio::time::sleep(backoff) => continue,
                }
            }
        };

        let connected_instant = Instant::now();
        let connected_at = now();
        let mut last_event_at: Option<i64> = None;
        let mut last_rx_at = Instant::now();
        eprintln!(
            "[prospero][feishu][bot={}] WebSocket connected",
            config.bot_id
        );
        supervisor
            .update_feishu_status_checked(
                &config.bot_id,
                config.worker_generation,
                BotFeishuRuntimeStatus {
                    state: FeishuConnectionState::Connected,
                    bot_name: resolved_name.clone(),
                    bot_open_id: resolved_open_id.clone(),
                    last_connected_at: Some(connected_at),
                    last_event_at,
                    last_error: None,
                    ..Default::default()
                },
            )
            .await;

        let (mut ws_sink, mut ws_source) = ws_stream.split();
        let (tx, mut rx) = mpsc::channel::<WsMessage>(64);

        let writer = tokio::spawn(async move {
            while let Some(msg) = rx.recv().await {
                if ws_sink.send(msg).await.is_err() {
                    break;
                }
            }
        });

        let mut ping_secs = client_config.ping_interval.unwrap_or(120).clamp(15, 300);
        let mut ping_timer = tokio::time::interval(Duration::from_secs(ping_secs));
        ping_timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        // Consume initial immediate tick before sending initial ping.
        ping_timer.tick().await;
        let _ = tx
            .send(WsMessage::Binary(
                PbbpFrame::new_ping(service_id).encode().into(),
            ))
            .await;

        let mut assembler = ChunkAssembler::default();
        let disconnect_reason: Option<String>;

        loop {
            tokio::select! {
                _ = stop.changed() => {
                    let _ = tx.send(WsMessage::Close(None)).await;
                    drop(tx);
                    let mut writer_handle = writer;
                    if tokio::time::timeout(Duration::from_secs(2), &mut writer_handle).await.is_err() {
                        writer_handle.abort();
                    }
                    eprintln!("[prospero][feishu][bot={}] worker stopped cleanly", config.bot_id);
                    return;
                }
                _ = ping_timer.tick() => {
                    if last_rx_at.elapsed() > Duration::from_secs(ping_secs * 2 + 15) {
                        disconnect_reason = Some("WebSocket 心跳响应超时".into());
                        break;
                    }
                    let ping = PbbpFrame::new_ping(service_id).encode();
                    if tx.send(WsMessage::Binary(ping.into())).await.is_err() {
                        disconnect_reason = Some("心跳发送失败".into());
                        break;
                    }
                }
                incoming = ws_source.next() => {
                    match incoming {
                        Some(Ok(WsMessage::Binary(bytes))) => {
                            last_rx_at = Instant::now();
                            let frame = match PbbpFrame::decode(&bytes) {
                                Ok(frame) => frame,
                                Err(err) => {
                                    eprintln!("[prospero][feishu][bot={}] decode frame error: {err}", config.bot_id);
                                    continue;
                                }
                            };
                            if frame.method == FRAME_TYPE_CONTROL {
                                if frame.header(HEADER_TYPE) == Some(MESSAGE_TYPE_PONG)
                                    && let Some(payload) = frame.payload.as_deref()
                                    && let Ok(conf) = serde_json::from_slice::<EndpointClientConfig>(payload)
                                    && let Some(next_ping) = conf.ping_interval
                                {
                                    let clamped = next_ping.clamp(15, 300);
                                    if clamped != ping_secs {
                                        ping_secs = clamped;
                                        ping_timer = tokio::time::interval(Duration::from_secs(ping_secs));
                                        ping_timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                                        ping_timer.tick().await;
                                    }
                                }
                                continue;
                            }
                            if frame.method == FRAME_TYPE_DATA {
                                let sum = frame.header_usize(HEADER_SUM).unwrap_or(1);
                                let seq = frame.header_usize(HEADER_SEQ).unwrap_or(0);
                                let msg_id = frame.header(HEADER_MESSAGE_ID).unwrap_or("").to_owned();
                                let msg_type = frame.header(HEADER_TYPE).unwrap_or("").to_owned();
                                let Some(raw_payload) = frame.payload.clone() else {
                                    continue;
                                };
                                let Some(payload) = assembler.push(&msg_id, sum, seq, raw_payload) else {
                                    continue;
                                };

                                // Acknowledge within 3 seconds immediately before launching agent work.
                                let ack = frame.into_event_ack(200, 1).encode();
                                let _ = tx.send(WsMessage::Binary(ack.into())).await;

                                if msg_type != MESSAGE_TYPE_EVENT {
                                    continue;
                                }

                                let event_ts = now();
                                last_event_at = Some(event_ts);
                                supervisor
                                    .update_feishu_status_checked(
                                        &config.bot_id,
                                        config.worker_generation,
                                        BotFeishuRuntimeStatus {
                                            state: FeishuConnectionState::Connected,
                                            bot_name: resolved_name.clone(),
                                            bot_open_id: resolved_open_id.clone(),
                                            last_connected_at: Some(connected_at),
                                            last_event_at,
                                            last_error: None,
                                            ..Default::default()
                                        },
                                    )
                                    .await;

                                if let Some(parsed) = parse_receive_event_with_name(
                                    &payload,
                                    resolved_open_id.as_deref(),
                                    resolved_name.as_deref(),
                                ) {
                                    let is_new = {
                                        let mut guard = dedupe.lock().await;
                                        guard.insert_event_and_message(&parsed.event_id, &parsed.message_id)
                                    };
                                    if is_new {
                                        let cfg = config.clone();
                                        let api_clone = api.clone();
                                        let sup_clone = supervisor.clone();
                                        let chat_locks_clone = Arc::clone(&chat_locks);
                                        tokio::spawn(async move {
                                            let chat_lock = {
                                                let mut map = chat_locks_clone.lock().await;
                                                if map.len() > 256 {
                                                    map.retain(|_, lock| Arc::strong_count(lock) > 1);
                                                }
                                                Arc::clone(
                                                    map.entry(parsed.chat_id.clone())
                                                        .or_insert_with(|| Arc::new(Mutex::new(()))),
                                                )
                                            };
                                            let _chat_guard = chat_lock.lock().await;
                                            dispatch_feishu_message(cfg, api_clone, sup_clone, parsed).await;
                                        });
                                    }
                                }
                            }
                        }
                        Some(Ok(WsMessage::Ping(payload))) => {
                            last_rx_at = Instant::now();
                            let _ = tx.send(WsMessage::Pong(payload)).await;
                        }
                        Some(Ok(WsMessage::Pong(_))) => {
                            last_rx_at = Instant::now();
                        }
                        Some(Ok(WsMessage::Close(frame))) => {
                            disconnect_reason = Some(match frame {
                                Some(f) => format!("连接关闭 ({}: {})", f.code, f.reason),
                                None => "飞书服务端断开连接".into(),
                            });
                            break;
                        }
                        Some(Ok(_)) => {
                            last_rx_at = Instant::now();
                        }
                        Some(Err(error)) => {
                            disconnect_reason = Some(format!("WebSocket 读取失败：{error}"));
                            break;
                        }
                        None => {
                            disconnect_reason = Some("WebSocket 连接已结束".into());
                            break;
                        }
                    }
                }
            }
        }

        writer.abort();
        if connected_instant.elapsed() >= Duration::from_secs(30) {
            attempt = 0;
        } else {
            attempt = attempt.saturating_add(1);
        }
        eprintln!(
            "[prospero][feishu][bot={}] disconnected (attempt={attempt}): {}",
            config.bot_id,
            disconnect_reason.as_deref().unwrap_or("unknown")
        );
        supervisor
            .update_feishu_status_checked(
                &config.bot_id,
                config.worker_generation,
                BotFeishuRuntimeStatus {
                    state: FeishuConnectionState::Reconnecting,
                    bot_name: resolved_name.clone(),
                    bot_open_id: resolved_open_id.clone(),
                    last_connected_at: Some(connected_at),
                    last_event_at,
                    last_error: disconnect_reason,
                    ..Default::default()
                },
            )
            .await;

        let backoff = reconnect_delay(
            attempt,
            client_config.reconnect_interval,
            client_config.reconnect_nonce,
        );
        tokio::select! {
            _ = stop.changed() => break,
            _ = tokio::time::sleep(backoff) => {}
        }
    }
}

fn parse_service_id(endpoint_url: &str) -> i32 {
    Url::parse(endpoint_url)
        .ok()
        .and_then(|url| {
            url.query_pairs()
                .find(|(key, _)| key == "service_id")
                .and_then(|(_, val)| val.parse::<i32>().ok())
        })
        .unwrap_or(0)
}

fn reconnect_delay(
    attempt: u32,
    server_interval_secs: Option<u64>,
    reconnect_nonce: Option<u64>,
) -> Duration {
    let base_secs = if attempt == 0 {
        server_interval_secs
            .filter(|s| *s > 0 && *s <= 30)
            .unwrap_or(2)
    } else {
        2u64.saturating_pow(attempt.min(5)).clamp(2, 60)
    };
    let nonce_cap = reconnect_nonce.unwrap_or(4).clamp(1, 8);
    let jitter_ms = ((now().unsigned_abs()) % (nonce_cap * 500 + 1)).min(3000);
    Duration::from_secs(base_secs) + Duration::from_millis(jitter_ms)
}

async fn reply_card_with_fallback(
    api: &FeishuApiClient,
    message_id: &str,
    title: &str,
    body: &str,
    note: Option<&str>,
    reply_in_thread: bool,
) -> Option<String> {
    let card = build_card_json(title, body, note);
    if let Ok(reply_id) = api.reply_card(message_id, &card, reply_in_thread).await {
        return Some(reply_id);
    }
    let simple = build_simple_markdown_card_json(title, body, note);
    if simple != card
        && let Ok(reply_id) = api.reply_card(message_id, &simple, reply_in_thread).await
    {
        return Some(reply_id);
    }
    api.reply_text(message_id, body, reply_in_thread)
        .await
        .ok()
        .filter(|id| !id.is_empty())
}

async fn patch_card_with_fallback(
    api: &FeishuApiClient,
    reply_message_id: &str,
    title: &str,
    body: &str,
    footer: Option<&str>,
) -> bool {
    let card = build_card_json(title, body, footer);
    if api.patch_card(reply_message_id, &card).await.is_ok() {
        return true;
    }
    let simple = build_simple_markdown_card_json(title, body, footer);
    simple != card && api.patch_card(reply_message_id, &simple).await.is_ok()
}

async fn dispatch_feishu_message(
    mut config: FeishuWorkerConfig,
    api: FeishuApiClient,
    supervisor: BotsSupervisor,
    msg: ParsedFeishuMessage,
) {
    let is_group = msg.chat_type == "group";
    let (group_trigger, streaming_card, live_bot_name) =
        supervisor.live_feishu_runtime_options(&config.bot_id).await;
    if let Some(name) = live_bot_name
        && !name.trim().is_empty()
    {
        config.bot_name = name;
    }
    if is_group && group_trigger == FeishuGroupTrigger::Mention && !msg.mentioned_bot {
        return;
    }

    let reply_in_thread = msg.root_id.is_some();
    let trimmed = msg.text.trim();
    if trimmed.is_empty() && msg.image_keys.is_empty() {
        if msg.is_unsupported_media {
            let _ = api
                .reply_text(
                    &msg.message_id,
                    "暂不支持直接解析此类飞书媒体消息，请附带文字说明",
                    reply_in_thread,
                )
                .await;
        }
        return;
    }

    let (chat_name, sender_name) = tokio::join!(
        async {
            if is_group {
                api.chat_name(&msg.chat_id).await
            } else {
                None
            }
        },
        async {
            match msg.sender_open_id.as_deref() {
                Some(open_id) => api.user_name(open_id).await,
                None => None,
            }
        }
    );

    if matches!(trimmed, "/whoami" | "/id") {
        if let Ok(identity) = supervisor
            .inspect_feishu_identity(
                &config.bot_id,
                msg.sender_open_id.as_deref(),
                sender_name.as_deref(),
                &msg.chat_id,
                chat_name.as_deref(),
            )
            .await
        {
            let policy_text = match identity.access_policy {
                FeishuAccessPolicy::Everyone => "全员可用",
                FeishuAccessPolicy::AdminsDmAllGroups => "私聊仅管理员 · 群聊全员可用",
                FeishuAccessPolicy::AdminsOnly => "仅管理员可用",
            };
            let uid_text = msg
                .sender_open_id
                .as_deref()
                .map(|id| format!("`{id}`"))
                .unwrap_or_else(|| "未知".into());
            let name_line = sender_name
                .as_deref()
                .map(|name| format!("- **姓名**: {name}\n"))
                .unwrap_or_default();
            let group_line = if is_group {
                let gname = chat_name
                    .as_deref()
                    .map(|n| format!(" ({n})"))
                    .unwrap_or_default();
                format!("- **当前群聊 ID**: `{}`{}\n", msg.chat_id, gname)
            } else {
                String::new()
            };
            let role_label = if identity.is_admin {
                "管理员"
            } else {
                "普通成员"
            };
            let body = format!(
                "{name_line}- **飞书 Open ID**: {uid_text}\n{group_line}- **当前权限角色**: {role_label}\n- **Bot 访问策略**: {policy_text}（已配置 {} 位管理员）\n\n提示：在 Prospero 桌面端「记忆与权限」可直接将最近发言成员一键设为管理员。",
                identity.admin_count
            );
            reply_card_with_fallback(
                &api,
                &msg.message_id,
                &format!("{} · 身份信息", config.bot_name),
                &body,
                Some("飞书 IM · 权限身份"),
                reply_in_thread,
            )
            .await;
        }
        return;
    }

    let parsed_new = parse_new_command(trimmed);
    let is_status_cmd = trimmed == "/status";
    let is_admin_command = is_status_cmd || parsed_new.is_some();

    let access = match supervisor
        .evaluate_feishu_access(
            &config.bot_id,
            is_group,
            msg.sender_open_id.as_deref(),
            sender_name.as_deref(),
            &msg.chat_id,
            chat_name.as_deref(),
            is_admin_command,
        )
        .await
    {
        Ok(decision) => decision,
        Err(_) => return,
    };

    if !access.allowed {
        if (!is_group || is_admin_command)
            && let Some(reason) = access.denial_reason
        {
            reply_card_with_fallback(
                &api,
                &msg.message_id,
                &format!("{} · 访问受限", config.bot_name),
                &reason,
                Some("权限控制"),
                reply_in_thread,
            )
            .await;
        }
        return;
    }

    if is_status_cmd {
        if let Ok(status_text) = supervisor
            .describe_feishu_status(&config.bot_id, &msg.chat_id)
            .await
        {
            reply_card_with_fallback(
                &api,
                &msg.message_id,
                &format!("{} · 状态", config.bot_name),
                &status_text,
                None,
                reply_in_thread,
            )
            .await;
        }
        return;
    }

    let (force_new, mut prompt) = if let Some(rest) = parsed_new {
        (true, rest)
    } else {
        (false, trimmed.to_owned())
    };

    if !access.is_admin
        && let Some(category) = super::detect_non_admin_governance_attempt(&prompt)
    {
        supervisor
            .record_feishu_denied_attempt(
                &config.bot_id,
                msg.sender_open_id.as_deref(),
                sender_name.as_deref(),
                &msg.chat_id,
                chat_name.as_deref(),
            )
            .await;
        let text = format!(
            "🔒 **权限受限**：普通成员无权执行「{category}」等管理或规则变更操作。\n\n该操作仅限授权管理员执行，本次指令已拦截且未生效。"
        );
        reply_card_with_fallback(
            &api,
            &msg.message_id,
            &format!("{} · 权限管控", config.bot_name),
            &text,
            Some("权限保护 · 已拦截"),
            reply_in_thread,
        )
        .await;
        return;
    }

    let channel = if is_group {
        BotThreadChannel::FeishuGroup
    } else {
        BotThreadChannel::FeishuP2p
    };

    let base_meta = FeishuThreadMetadata {
        chat_name: chat_name.clone(),
        sender_id: msg.sender_open_id.clone(),
        sender_name: sender_name.clone(),
        message_preview: if !prompt.is_empty() {
            Some(prompt.clone())
        } else if !msg.image_keys.is_empty() {
            Some(if msg.image_keys.len() == 1 {
                "[图片]".to_owned()
            } else {
                format!("[{} 张图片]", msg.image_keys.len())
            })
        } else {
            None
        },
    };

    if force_new && prompt.is_empty() && msg.image_keys.is_empty() {
        let new_title = if is_group {
            chat_name
                .as_deref()
                .map(|name| format!("{name} · 新话题"))
                .unwrap_or_else(|| "新话题".into())
        } else {
            sender_name
                .as_deref()
                .map(|name| format!("{name} · 新话题"))
                .unwrap_or_else(|| "新话题".into())
        };
        match supervisor
            .create_feishu_thread(&config.bot_id, &msg.chat_id, channel, &new_title, base_meta)
            .await
        {
            Ok(thread) => {
                let text = format!("已开启新话题：**{}**\n请直接发送下一条消息。", thread.title);
                if let Some(reply_id) = reply_card_with_fallback(
                    &api,
                    &msg.message_id,
                    &config.bot_name,
                    &text,
                    Some("飞书 IM · 新话题"),
                    reply_in_thread,
                )
                .await
                {
                    supervisor
                        .record_feishu_reply(&config.bot_id, &reply_id, &thread.id)
                        .await;
                }
            }
            Err(error) => {
                let _ = api
                    .reply_text(
                        &msg.message_id,
                        &format!("创建话题失败：{error}"),
                        reply_in_thread,
                    )
                    .await;
            }
        }
        return;
    }

    let user_body_hint: String = if !prompt.trim().is_empty() {
        prompt.chars().take(64).collect()
    } else if !msg.image_keys.is_empty() {
        "[图片]".to_owned()
    } else {
        String::new()
    };
    let quoted = match msg.parent_id.as_deref() {
        Some(parent_id) => api.fetch_quoted_message(parent_id).await,
        None => None,
    };
    let (image_refs, mut skipped_images) = select_image_refs(
        &msg.message_id,
        &msg.image_keys,
        quoted.as_ref(),
        MAX_FEISHU_IMAGES,
    );
    let mut attachments = Vec::new();
    let mut quoted_images_loaded = 0usize;
    let mut current_images_loaded = 0usize;
    let mut total_b64_chars = 0usize;
    let mut first_image_error: Option<String> = None;

    for img_ref in image_refs {
        match api
            .download_message_image(&img_ref.message_id, &img_ref.image_key)
            .await
        {
            Ok(attachment) => {
                let next_total = total_b64_chars.saturating_add(attachment.data_b64.len());
                if next_total > MAX_FEISHU_TOTAL_B64_CHARS {
                    skipped_images += 1;
                    if first_image_error.is_none() {
                        first_image_error = Some("部分图片因总大小超出 15 MiB 限制未附带".into());
                    }
                    continue;
                }
                total_b64_chars = next_total;
                if img_ref.is_quoted {
                    quoted_images_loaded += 1;
                } else {
                    current_images_loaded += 1;
                }
                attachments.push(attachment);
            }
            Err(error) => {
                eprintln!(
                    "[prospero][feishu] download image {}/{} failed: {error}",
                    img_ref.message_id, img_ref.image_key
                );
                if first_image_error.is_none() {
                    first_image_error = Some(error.to_string());
                }
            }
        }
    }

    let has_quoted_text = quoted
        .as_ref()
        .and_then(|q| q.text.as_deref())
        .is_some_and(|t| !t.trim().is_empty());
    if prompt.trim().is_empty() && !has_quoted_text && attachments.is_empty() {
        let reason = first_image_error
            .as_deref()
            .unwrap_or("未获取到有效图片内容");
        let _ = api
            .reply_text(
                &msg.message_id,
                &format!("⚠️ 无法读取图片：{reason}"),
                reply_in_thread,
            )
            .await;
        return;
    }

    prompt = compose_feishu_prompt(
        &prompt,
        quoted.as_ref().and_then(|q| q.text.as_deref()),
        quoted_images_loaded,
        current_images_loaded,
        first_image_error.as_deref(),
        skipped_images,
    );

    let (dispatch_prompt, thread_title_hint) = match supervisor
        .prepare_feishu_memory_turn(FeishuMemoryTurnInput {
            bot_id: config.bot_id.clone(),
            chat_id: msg.chat_id.clone(),
            is_group,
            chat_name,
            sender_open_id: msg.sender_open_id.clone(),
            sender_name,
            sender_is_admin: access.is_admin,
            user_prompt: prompt.clone(),
        })
        .await
    {
        Ok(prepared) => (prepared.augmented_prompt, prepared.thread_title_hint),
        Err(error) => {
            if !access.is_admin {
                let _ = api
                    .reply_text(
                        &msg.message_id,
                        &format!("安全上下文初始化失败，已拒绝执行：{error}"),
                        reply_in_thread,
                    )
                    .await;
                return;
            }
            (prompt.clone(), prompt.clone())
        }
    };

    let thread = match supervisor
        .resolve_or_create_feishu_thread(
            &config.bot_id,
            &msg.chat_id,
            channel,
            msg.root_id.as_deref().or(msg.parent_id.as_deref()),
            &thread_title_hint,
            force_new,
            base_meta,
        )
        .await
    {
        Ok(thread) => thread,
        Err(error) => {
            let _ = api
                .reply_text(
                    &msg.message_id,
                    &format!("无法启动 Bot 会话：{error}"),
                    reply_in_thread,
                )
                .await;
            return;
        }
    };

    let session_id = thread.session_id.clone();
    let baseline = supervisor
        .database()
        .read("feishu.timeline_baseline", {
            let session_id = session_id.clone();
            move |store| {
                let head = store.session(&session_id)?;
                let page = store.timeline(
                    &session_id,
                    TimelineQuery {
                        before: None,
                        after: None,
                        limit: Some(1),
                    },
                )?;
                let was_idle = matches!(
                    head.status,
                    SessionStatus::Idle | SessionStatus::Completed | SessionStatus::Failed
                );
                Ok((page.latest_position, was_idle))
            }
        })
        .await;
    let (baseline_pos, was_idle) = match baseline {
        Ok(values) => values,
        Err(error) => {
            let _ = api
                .reply_text(
                    &msg.message_id,
                    &format!("读取会话状态失败：{error}"),
                    reply_in_thread,
                )
                .await;
            return;
        }
    };

    let card_message_id = if streaming_card {
        let initial = build_card_json(
            &config.bot_name,
            "⏳ 正在思考…",
            Some(&format!("话题：{}", thread.title)),
        );
        match api
            .reply_card(&msg.message_id, &initial, reply_in_thread)
            .await
        {
            Ok(reply_id) => {
                supervisor
                    .record_feishu_reply(&config.bot_id, &reply_id, &thread.id)
                    .await;
                Some(reply_id)
            }
            Err(_) => None,
        }
    } else {
        None
    };

    let was_admin_turn = access.is_admin;
    let non_admin_guard = if !was_admin_turn {
        match supervisor.begin_non_admin_guard(&config.bot_id).await {
            Ok(guard) => Some(guard),
            Err(error) => {
                let _ = api
                    .reply_text(
                        &msg.message_id,
                        &format!("工作区安全保护初始化失败，已拒绝执行：{error}"),
                        reply_in_thread,
                    )
                    .await;
                return;
            }
        }
    } else {
        None
    };

    supervisor
        .agents()
        .set_control_environment_disabled(&session_id, !was_admin_turn);
    let _ = supervisor
        .agents()
        .set_approval_policy(
            &session_id,
            if was_admin_turn {
                ApprovalPolicy::Auto
            } else {
                ApprovalPolicy::Standard
            },
        )
        .await;

    if let Err(error) = supervisor
        .agents()
        .send(&session_id, dispatch_prompt.clone(), None, attachments)
        .await
    {
        if let Some(guard) = non_admin_guard {
            let _ = supervisor.finish_non_admin_guard(guard).await;
        }
        let err_text = format!("发送指令失败：{error}");
        if let Some(reply_id) = card_message_id.as_deref() {
            let card = build_card_json(&config.bot_name, &err_text, Some("执行失败"));
            let _ = api.patch_card(reply_id, &card).await;
        } else {
            let _ = api
                .reply_text(&msg.message_id, &err_text, reply_in_thread)
                .await;
        }
        return;
    }

    let bot_id = config.bot_id.clone();
    stream_turn_to_feishu(
        config,
        api,
        supervisor.clone(),
        msg.message_id,
        reply_in_thread,
        card_message_id,
        streaming_card,
        thread.id,
        thread.title,
        session_id,
        baseline_pos,
        was_idle,
        user_body_hint,
    )
    .await;

    if let Some(guard) = non_admin_guard {
        let _ = supervisor.finish_non_admin_guard(guard).await;
    } else if was_admin_turn {
        supervisor.record_admin_feishu_turn_completed(&bot_id).await;
    }

    supervisor.notify_memory_updated().await;
}

fn parse_new_command(trimmed: &str) -> Option<String> {
    for prefix in ["/new", "/reset"] {
        if trimmed == prefix {
            return Some(String::new());
        }
        if let Some(rest) = trimmed.strip_prefix(prefix)
            && rest.starts_with(char::is_whitespace)
        {
            return Some(rest.trim().to_owned());
        }
    }
    None
}

#[allow(clippy::too_many_arguments)]
async fn stream_turn_to_feishu(
    config: FeishuWorkerConfig,
    api: FeishuApiClient,
    supervisor: BotsSupervisor,
    incoming_message_id: String,
    reply_in_thread: bool,
    card_message_id: Option<String>,
    streaming_card: bool,
    thread_id: String,
    thread_title: String,
    session_id: String,
    baseline_pos: i64,
    was_idle: bool,
    user_body_hint: String,
) {
    let mut changes = supervisor.agents().changes().subscribe();
    let deadline = tokio::time::Instant::now() + MAX_WATCH_DURATION;
    let mut target_turn_id: Option<String> = None;
    let mut last_pushed_content = String::new();
    let mut last_patch_at = Instant::now() - STREAM_THROTTLE;
    let mut consecutive_failures: u32 = 0;
    let mut saw_running = false;

    loop {
        let snapshot = read_turn_snapshot(
            &supervisor,
            &session_id,
            baseline_pos,
            was_idle,
            &user_body_hint,
            target_turn_id.as_deref(),
        )
        .await;

        if let Ok(snapshot) = snapshot {
            if target_turn_id.is_none() && snapshot.turn_id.is_some() {
                target_turn_id = snapshot.turn_id.clone();
            }
            if matches!(
                snapshot.session_status,
                SessionStatus::Starting | SessionStatus::Running
            ) {
                saw_running = true;
            }

            let finished = snapshot.turn_ended
                || (saw_running
                    && target_turn_id.is_some()
                    && matches!(
                        snapshot.session_status,
                        SessionStatus::Idle | SessionStatus::Completed | SessionStatus::Failed
                    ));

            let body = if !snapshot.assistant_text.is_empty() {
                if let Some(tool) = snapshot.active_tool.as_deref().filter(|_| !finished) {
                    format!("{}\n\n> 🔧 正在执行 `{tool}`…", snapshot.assistant_text)
                } else {
                    snapshot.assistant_text.clone()
                }
            } else if let Some(err) = snapshot.error_text.as_deref() {
                format!("❌ 执行出错：{err}")
            } else if let Some(tool) = snapshot.active_tool.as_deref() {
                format!("🔧 正在调用工具 `{tool}`…")
            } else if finished {
                "（本轮已完成，无文本输出）".into()
            } else {
                "⏳ 正在思考…".into()
            };

            if finished {
                let footer = format!("{} · 已完成", thread_title);
                let chunks = split_markdown_chunks(&body, MAX_CARD_CHARS);
                let total = chunks.len();
                for (idx, chunk) in chunks.into_iter().enumerate() {
                    let chunk_footer = if total > 1 {
                        format!("{footer} ({}/{total})", idx + 1)
                    } else {
                        footer.clone()
                    };
                    if idx == 0
                        && let Some(reply_id) = card_message_id.as_deref()
                    {
                        if !patch_card_with_fallback(
                            &api,
                            reply_id,
                            &config.bot_name,
                            &chunk,
                            Some(&chunk_footer),
                        )
                        .await
                            && let Ok(fallback_id) = api
                                .reply_text(&incoming_message_id, &chunk, reply_in_thread)
                                .await
                            && !fallback_id.is_empty()
                        {
                            supervisor
                                .record_feishu_reply(&config.bot_id, &fallback_id, &thread_id)
                                .await;
                        }
                    } else if let Some(reply_id) = reply_card_with_fallback(
                        &api,
                        &incoming_message_id,
                        &config.bot_name,
                        &chunk,
                        Some(&chunk_footer),
                        reply_in_thread,
                    )
                    .await
                    {
                        supervisor
                            .record_feishu_reply(&config.bot_id, &reply_id, &thread_id)
                            .await;
                    }
                }
                break;
            }

            let effective_throttle =
                STREAM_THROTTLE * 2u32.saturating_pow(consecutive_failures.min(3));
            if streaming_card
                && let Some(reply_id) = card_message_id.as_deref()
                && body != last_pushed_content
                && last_patch_at.elapsed() >= effective_throttle
            {
                let footer = format!("{} · 生成中", thread_title);
                last_patch_at = Instant::now();
                if patch_card_with_fallback(&api, reply_id, &config.bot_name, &body, Some(&footer))
                    .await
                {
                    last_pushed_content = body;
                    consecutive_failures = 0;
                } else {
                    consecutive_failures = consecutive_failures.saturating_add(1);
                }
            }
        }

        let effective_throttle = STREAM_THROTTLE * 2u32.saturating_pow(consecutive_failures.min(3));
        let sleep_until = (last_patch_at + effective_throttle).min(deadline.into_std());
        let wait_ms = sleep_until
            .saturating_duration_since(Instant::now())
            .max(Duration::from_millis(250));

        tokio::select! {
            _ = tokio::time::sleep_until(deadline) => {
                if let Some(reply_id) = card_message_id.as_deref() {
                    let card = build_card_json(
                        &config.bot_name,
                        if last_pushed_content.is_empty() { "⏱️ 任务仍在后台执行，可在 Prospero 桌面端查看实时进展。" } else { &last_pushed_content },
                        Some(&format!("{} · 转入后台", thread_title)),
                    );
                    let _ = api.patch_card(reply_id, &card).await;
                }
                break;
            }
            _ = tokio::time::sleep(wait_ms) => {}
            changed = changes.changed() => {
                if changed.is_err() {
                    break;
                }
            }
        }
    }
}

struct TurnSnapshot {
    session_status: SessionStatus,
    turn_id: Option<String>,
    assistant_text: String,
    active_tool: Option<String>,
    error_text: Option<String>,
    turn_ended: bool,
}

async fn read_turn_snapshot(
    supervisor: &BotsSupervisor,
    session_id: &str,
    baseline_pos: i64,
    was_idle: bool,
    user_body_hint: &str,
    known_turn_id: Option<&str>,
) -> Result<TurnSnapshot> {
    let sid = session_id.to_owned();
    let user_body_hint = user_body_hint.to_owned();
    let known_turn = known_turn_id.map(str::to_owned);
    supervisor
        .database()
        .read("feishu.turn_snapshot", move |store| {
            let head = store.session(&sid)?;
            let mut items = Vec::new();
            let mut cursor = baseline_pos;
            for _ in 0..20 {
                let page = store.timeline(
                    &sid,
                    TimelineQuery {
                        before: None,
                        after: Some(cursor),
                        limit: Some(100),
                    },
                )?;
                if page.items.is_empty() {
                    break;
                }
                let next_cursor = page.latest_position;
                items.extend(page.items);
                if next_cursor <= cursor {
                    break;
                }
                cursor = next_cursor;
            }
            let turn_id = known_turn.or_else(|| {
                if was_idle {
                    items
                        .iter()
                        .find(|record| {
                            matches!(
                                record.body,
                                TimelineBody::Message {
                                    role: MessageRole::User,
                                    ..
                                }
                            )
                        })
                        .or_else(|| items.first())
                        .map(|record| record.turn_id.clone())
                } else {
                    items
                        .iter()
                        .find(|record| {
                            matches!(
                                record.body,
                                TimelineBody::Message {
                                    role: MessageRole::User,
                                    ..
                                }
                            ) && (user_body_hint.is_empty()
                                || record.preview.contains(&user_body_hint))
                        })
                        .map(|record| record.turn_id.clone())
                }
            });

            let Some(ref active_turn) = turn_id else {
                return Ok(TurnSnapshot {
                    session_status: head.status,
                    turn_id: None,
                    assistant_text: String::new(),
                    active_tool: None,
                    error_text: None,
                    turn_ended: false,
                });
            };

            let mut assistant_parts = Vec::new();
            let mut active_tool = None;
            let mut error_text = None;
            let mut turn_ended = false;

            for record in items.iter().filter(|r| &r.turn_id == active_turn) {
                match &record.body {
                    TimelineBody::Message {
                        role: MessageRole::Assistant,
                        ..
                    } => {
                        let text = if record.truncated {
                            store
                                .timeline_text(&sid, &record.id, TimelineTextQuery::default())
                                .map(|page| page.text)
                                .unwrap_or_else(|_| record.preview.clone())
                        } else {
                            record.preview.clone()
                        };
                        if !text.trim().is_empty() {
                            assistant_parts.push(text);
                        }
                    }
                    TimelineBody::Tool { name, state, .. } => {
                        if *state == crate::protocol::ToolState::Running {
                            active_tool = Some(name.clone());
                        } else if active_tool.as_deref() == Some(name.as_str()) {
                            active_tool = None;
                        }
                    }
                    TimelineBody::Error { .. } => {
                        let text = if record.truncated {
                            store
                                .timeline_text(&sid, &record.id, TimelineTextQuery::default())
                                .map(|page| page.text)
                                .unwrap_or_else(|_| record.preview.clone())
                        } else {
                            record.preview.clone()
                        };
                        if !text.trim().is_empty() {
                            error_text = Some(text);
                        }
                    }
                    TimelineBody::TurnEnd { .. } => {
                        turn_ended = true;
                    }
                    _ => {}
                }
            }

            Ok(TurnSnapshot {
                session_status: head.status,
                turn_id,
                assistant_text: assistant_parts.join("\n\n"),
                active_tool,
                error_text,
                turn_ended,
            })
        })
        .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_group_mention_text_and_strips_bot_tag() {
        let payload = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": {
                "event_id": "evt_1",
                "event_type": "im.message.receive_v1"
            },
            "event": {
                "sender": { "sender_type": "user" },
                "message": {
                    "message_id": "om_123",
                    "chat_id": "oc_group1",
                    "chat_type": "group",
                    "message_type": "text",
                    "content": r#"{"text":"@_user_1 请帮我总结项目进度 @_user_2"}"#,
                    "mentions": [
                        {
                            "key": "@_user_1",
                            "name": "ResearchBot",
                            "id": { "open_id": "ou_bot" }
                        },
                        {
                            "key": "@_user_2",
                            "name": "Alice",
                            "id": { "open_id": "ou_alice" }
                        }
                    ]
                }
            }
        }))
        .unwrap();

        let parsed = parse_receive_event(&payload, Some("ou_bot")).expect("should parse");
        assert!(parsed.mentioned_bot);
        assert_eq!(parsed.chat_type, "group");
        assert_eq!(parsed.text, "请帮我总结项目进度 @Alice");
    }

    #[test]
    fn ignores_non_user_sender_and_detects_other_mention_only() {
        let bot_sender = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": { "event_id": "evt_2", "event_type": "im.message.receive_v1" },
            "event": {
                "sender": { "sender_type": "app" },
                "message": {
                    "message_id": "om_2",
                    "chat_id": "oc_1",
                    "chat_type": "p2p",
                    "message_type": "text",
                    "content": r#"{"text":"hello"}"#
                }
            }
        }))
        .unwrap();
        assert!(parse_receive_event(&bot_sender, Some("ou_bot")).is_none());

        let other_mention = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": { "event_id": "evt_3", "event_type": "im.message.receive_v1" },
            "event": {
                "sender": { "sender_type": "user" },
                "message": {
                    "message_id": "om_3",
                    "chat_id": "oc_group",
                    "chat_type": "group",
                    "message_type": "text",
                    "content": r#"{"text":"@_user_1 hi"}"#,
                    "mentions": [
                        { "key": "@_user_1", "name": "Bob", "id": { "open_id": "ou_bob" } }
                    ]
                }
            }
        }))
        .unwrap();
        let parsed = parse_receive_event(&other_mention, Some("ou_bot")).unwrap();
        assert!(!parsed.mentioned_bot);
        assert_eq!(parsed.text, "@Bob hi");
    }

    #[test]
    fn extracts_post_rich_text_and_new_command() {
        let payload = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": { "event_id": "evt_4", "event_type": "im.message.receive_v1" },
            "event": {
                "sender": { "sender_type": "user" },
                "message": {
                    "message_id": "om_4",
                    "chat_id": "oc_p2p",
                    "chat_type": "p2p",
                    "message_type": "post",
                    "content": serde_json::to_string(&json!({
                        "zh_cn": {
                            "title": "周报",
                            "content": [[
                                { "tag": "text", "text": "/new " },
                                { "tag": "text", "text": "整理本周工作" }
                            ]]
                        }
                    })).unwrap()
                }
            }
        }))
        .unwrap();
        let parsed = parse_receive_event(&payload, Some("ou_bot")).unwrap();
        assert_eq!(parsed.text, "周报\n/new 整理本周工作");
        assert_eq!(parse_new_command("/new 帮我查下"), Some("帮我查下".into()));
        assert_eq!(parse_new_command("/reset"), Some(String::new()));
        assert_eq!(parse_new_command("/news"), None);
    }

    #[test]
    fn builds_update_multi_markdown_card() {
        let card = build_card_json("ResearchBot", "**Hello**\nWorld", Some("话题 · 完成"));
        assert_eq!(card["schema"], "2.0");
        assert_eq!(card["config"]["update_multi"], true);
        assert_eq!(card["config"]["width_mode"], "fill");
        assert_eq!(card["body"]["elements"][0]["tag"], "markdown");
        assert_eq!(card["body"]["elements"][1]["tag"], "hr");
        assert_eq!(card["body"]["elements"][2]["tag"], "markdown");
        assert_eq!(card["body"]["elements"][2]["text_size"], "notation");
    }

    #[test]
    fn converts_markdown_tables_to_card_v2_table_elements_and_ignores_code_fences() {
        let sample = "\
「示例项目群」群目前共 12 人：

| | 成员 |
|---|---|
| 👑 群主 | 林一 |
| 成员 | 陈二、周三 |

```markdown
| a | b |
|---|---|
| 1 | 2 |
```

需要我帮大家做点什么吗？";

        let card = build_card_json("示例助手", sample, Some("示例项目群 · 已完成"));
        let elements = card["body"]["elements"].as_array().unwrap();
        assert_eq!(elements[0]["tag"], "markdown");
        assert!(
            elements[0]["content"]
                .as_str()
                .unwrap()
                .contains("群目前共 12 人")
        );
        assert_eq!(elements[1]["tag"], "table");
        assert_eq!(elements[1]["row_height"], "auto");
        assert_eq!(elements[1]["columns"][0]["display_name"], " ");
        assert_eq!(elements[1]["columns"][0]["data_type"], "lark_md");
        assert_eq!(elements[1]["columns"][1]["display_name"], "成员");
        assert_eq!(elements[1]["rows"][0]["c0"], "👑 群主");
        assert_eq!(elements[1]["rows"][0]["c1"], "林一");
        assert_eq!(elements[1]["rows"][1]["c0"], "成员");
        assert_eq!(elements[1]["rows"][1]["c1"], "陈二、周三");
        // Code fence table stays verbatim inside markdown element, not converted into a table.
        assert_eq!(elements[2]["tag"], "markdown");
        assert!(
            elements[2]["content"]
                .as_str()
                .unwrap()
                .contains("```markdown")
        );
        assert!(
            elements[2]["content"]
                .as_str()
                .unwrap()
                .contains("需要我帮大家做点什么吗")
        );
        assert_eq!(elements[3]["tag"], "hr");
        assert_eq!(elements[4]["tag"], "markdown");
        assert_eq!(elements[4]["text_size"], "notation");
    }

    #[test]
    fn extracts_sender_open_id_and_fallbacks() {
        let open_id_payload = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": { "event_id": "evt_sender_1", "event_type": "im.message.receive_v1" },
            "event": {
                "sender": {
                    "sender_type": "user",
                    "sender_id": { "open_id": "ou_alice", "user_id": "u_alice" }
                },
                "message": {
                    "message_id": "om_s1",
                    "chat_id": "oc_group_1",
                    "chat_type": "group",
                    "message_type": "text",
                    "content": r#"{"text":"hello"}"#
                }
            }
        }))
        .unwrap();
        let parsed = parse_receive_event(&open_id_payload, Some("ou_bot")).unwrap();
        assert_eq!(parsed.sender_open_id.as_deref(), Some("ou_alice"));

        let fallback_payload = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": { "event_id": "evt_sender_2", "event_type": "im.message.receive_v1" },
            "event": {
                "sender": {
                    "sender_type": "user",
                    "sender_id": { "open_id": " ", "user_id": "u_fallback" }
                },
                "message": {
                    "message_id": "om_s2",
                    "chat_id": "oc_p2p_1",
                    "chat_type": "p2p",
                    "message_type": "text",
                    "content": r#"{"text":"hi"}"#
                }
            }
        }))
        .unwrap();
        let parsed_fallback = parse_receive_event(&fallback_payload, Some("ou_bot")).unwrap();
        assert_eq!(
            parsed_fallback.sender_open_id.as_deref(),
            Some("u_fallback")
        );
    }

    #[test]
    fn builds_proactive_chat_card_message_payload() {
        let card = build_card_json(
            "⏰ 每日早报",
            "今日任务一切正常",
            Some("Prospero Bot 后台任务"),
        );
        let payload = build_chat_card_message_payload("oc_chat_123", &card);
        assert_eq!(payload["receive_id"], "oc_chat_123");
        assert_eq!(payload["msg_type"], "interactive");
        let content_str = payload["content"]
            .as_str()
            .expect("content must be JSON string");
        let parsed: Value = serde_json::from_str(content_str).unwrap();
        assert_eq!(parsed["schema"], "2.0");
        assert_eq!(parsed["header"]["title"]["content"], "⏰ 每日早报");
    }

    #[test]
    fn parses_post_links_null_mentions_and_unsupported_media() {
        let post_payload = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": { "event_id": "evt_post_1", "event_type": "im.message.receive_v1" },
            "event": {
                "sender": { "sender_type": "user", "sender_id": { "open_id": "ou_u1" } },
                "message": {
                    "message_id": "om_post_1",
                    "chat_id": "oc_g1",
                    "chat_type": "group",
                    "message_type": "post",
                    "content": r#"{"title":"周报","content":[[{"tag":"at","user_id":"ou_bot"},{"tag":"text","text":"请看"},{"tag":"a","text":"设计文档","href":"https://example.com/doc"}]]}"#,
                    "mentions": [
                        { "key": "@_user_1", "id": null, "name": "ProsperoBot" }
                    ]
                }
            }
        }))
        .unwrap();
        let parsed =
            parse_receive_event_with_name(&post_payload, Some("ou_bot"), Some("ProsperoBot"))
                .unwrap();
        assert!(parsed.mentioned_bot);
        assert!(!parsed.is_unsupported_media);
        assert!(parsed.text.contains("[设计文档](https://example.com/doc)"));
        assert!(!parsed.text.contains("@ProsperoBot"));

        let img_payload = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": { "event_id": "evt_img_1", "event_type": "im.message.receive_v1" },
            "event": {
                "sender": { "sender_type": "user", "sender_id": { "open_id": "ou_u1" } },
                "message": {
                    "message_id": "om_img_1",
                    "chat_id": "oc_p2p_1",
                    "chat_type": "p2p",
                    "message_type": "image",
                    "content": r#"{"image_key":"img_v2_abc"}"#
                }
            }
        }))
        .unwrap();
        let img = parse_receive_event(&img_payload, Some("ou_bot")).unwrap();
        assert!(img.text.is_empty());
        assert!(!img.is_unsupported_media);
        assert_eq!(img.image_keys, vec!["img_v2_abc"]);

        let audio_payload = serde_json::to_vec(&json!({
            "schema": "2.0",
            "header": { "event_id": "evt_audio_1", "event_type": "im.message.receive_v1" },
            "event": {
                "sender": { "sender_type": "user" },
                "message": {
                    "message_id": "om_audio_1",
                    "chat_id": "oc_p2p_1",
                    "chat_type": "p2p",
                    "message_type": "audio",
                    "content": r#"{"file_key":"file_audio_1","duration":1200}"#
                }
            }
        }))
        .unwrap();
        let audio = parse_receive_event(&audio_payload, Some("ou_bot")).unwrap();
        assert!(audio.text.is_empty());
        assert!(audio.image_keys.is_empty());
        assert!(audio.is_unsupported_media);
    }

    #[test]
    fn extracts_post_images_with_dedup_and_supports_select_and_compose_helpers() {
        let post_content = serde_json::to_string(&json!({
            "zh_cn": {
                "title": "截图反馈",
                "content": [
                    [
                        { "tag": "text", "text": "第一张：" },
                        { "tag": "img", "image_key": "img_1" }
                    ],
                    [
                        { "tag": "img", "image_key": "img_2" },
                        { "tag": "img", "image_key": "img_1" }
                    ]
                ]
            }
        }))
        .unwrap();
        let extracted = extract_message_content("post", &post_content);
        assert!(!extracted.is_unsupported_media);
        assert_eq!(extracted.text, "截图反馈\n第一张：");
        assert_eq!(extracted.image_keys, vec!["img_1", "img_2"]);

        let quoted = FeishuQuotedMessage {
            message_id: "om_parent".into(),
            text: Some("原报错如下".into()),
            image_keys: vec!["q_img_1".into(), "q_img_2".into(), "q_img_3".into()],
        };
        let (refs, skipped) = select_image_refs(
            "om_curr",
            &[
                "c_img_1".into(),
                "c_img_2".into(),
                "c_img_3".into(),
                "c_img_4".into(),
            ],
            Some(&quoted),
            6,
        );
        assert_eq!(skipped, 1);
        assert_eq!(refs.len(), 6);
        assert!(refs[0].is_quoted && refs[0].image_key == "q_img_1");
        assert!(refs[1].is_quoted && refs[1].image_key == "q_img_2");
        assert!(!refs[2].is_quoted && refs[2].image_key == "c_img_1");
        assert!(!refs[5].is_quoted && refs[5].image_key == "c_img_4");

        let prompt_quoted_img = compose_feishu_prompt("帮我看下这个报错", None, 1, 0, None, 0);
        assert_eq!(
            prompt_quoted_img,
            "[引用消息]: （引用消息包含 1 张图片，已作为附件提供）\n\n帮我看下这个报错"
        );

        let prompt_quoted_both =
            compose_feishu_prompt("怎么修", Some("线上截图"), 2, 1, Some("缺少读取权限"), 1);
        assert!(prompt_quoted_both.contains("[引用消息]: 线上截图"));
        assert!(prompt_quoted_both.contains("引用消息包含 2 张图片"));
        assert!(prompt_quoted_both.contains("怎么修"));
        assert!(prompt_quoted_both.contains("图片拉取提示：缺少读取权限"));
        assert!(prompt_quoted_both.contains("另有 1 张图片超出单轮 6 张上限未附带"));

        let prompt_pure_img = compose_feishu_prompt("", None, 0, 1, None, 0);
        assert_eq!(prompt_pure_img, "请查看并分析发送的图片。");
    }

    #[tokio::test]
    async fn fetches_quoted_images_and_handles_token_refresh_and_permission_errors() {
        use axum::{
            Router,
            extract::{Path as AxumPath, State},
            http::{HeaderMap, StatusCode},
            response::IntoResponse,
            routing::{get, post},
        };
        use std::sync::atomic::{AtomicUsize, Ordering};

        #[derive(Clone, Default)]
        struct MockState {
            token_calls: Arc<AtomicUsize>,
            resource_calls: Arc<AtomicUsize>,
        }

        const VALID_PNG: &[u8] = &[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0];

        async fn issue_token(State(state): State<MockState>) -> impl IntoResponse {
            let seq = state.token_calls.fetch_add(1, Ordering::SeqCst) + 1;
            axum::Json(json!({
                "code": 0,
                "msg": "ok",
                "tenant_access_token": format!("t-mock-{seq}"),
                "expire": 7200
            }))
        }

        async fn get_message(AxumPath(message_id): AxumPath<String>) -> impl IntoResponse {
            match message_id.as_str() {
                "om_img_parent" => axum::Json(json!({
                    "code": 0,
                    "msg": "ok",
                    "data": {
                        "items": [{
                            "message_id": "om_img_parent",
                            "msg_type": "image",
                            "body": { "content": r#"{"image_key":"img_parent_png"}"# }
                        }]
                    }
                }))
                .into_response(),
                "om_post_parent" => axum::Json(json!({
                    "code": 0,
                    "msg": "ok",
                    "data": {
                        "items": [{
                            "message_id": "om_post_parent",
                            "msg_type": "post",
                            "body": {
                                "content": r#"{"zh_cn":{"title":"日志","content":[[{"tag":"text","text":"报错详情"},{"tag":"img","image_key":"img_post_png"}]]}}"#
                            }
                        }]
                    }
                }))
                .into_response(),
                _ => (
                    StatusCode::NOT_FOUND,
                    axum::Json(json!({ "code": 230001, "msg": "not found" })),
                )
                    .into_response(),
            }
        }

        async fn get_resource(
            State(state): State<MockState>,
            AxumPath((_message_id, image_key)): AxumPath<(String, String)>,
            headers: HeaderMap,
        ) -> impl IntoResponse {
            let auth = headers
                .get(axum::http::header::AUTHORIZATION)
                .and_then(|v| v.to_str().ok())
                .unwrap_or("");
            match image_key.as_str() {
                "img_parent_png" | "img_post_png" => (
                    [(axum::http::header::CONTENT_TYPE, "image/png")],
                    VALID_PNG.to_vec(),
                )
                    .into_response(),
                "img_refresh_png" => {
                    let attempt = state.resource_calls.fetch_add(1, Ordering::SeqCst);
                    if attempt == 0 && auth == "Bearer t-mock-1" {
                        (
                            StatusCode::OK,
                            axum::Json(json!({ "code": 99991663, "msg": "token expired" })),
                        )
                            .into_response()
                    } else {
                        (
                            [(axum::http::header::CONTENT_TYPE, "image/png")],
                            VALID_PNG.to_vec(),
                        )
                            .into_response()
                    }
                }
                "img_forbidden" => (
                    StatusCode::FORBIDDEN,
                    axum::Json(json!({ "code": 99991672, "msg": "no permission" })),
                )
                    .into_response(),
                "img_bad_bytes" => (
                    [(axum::http::header::CONTENT_TYPE, "application/octet-stream")],
                    b"not-an-image".to_vec(),
                )
                    .into_response(),
                _ => (
                    StatusCode::NOT_FOUND,
                    axum::Json(json!({ "code": 230001, "msg": "missing" })),
                )
                    .into_response(),
            }
        }

        let state = MockState::default();
        let app = Router::new()
            .route(
                "/open-apis/auth/v3/tenant_access_token/internal",
                post(issue_token),
            )
            .route("/open-apis/im/v1/messages/{message_id}", get(get_message))
            .route(
                "/open-apis/im/v1/messages/{message_id}/resources/{image_key}",
                get(get_resource),
            )
            .with_state(state.clone());

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server_task = tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });

        let client = FeishuApiClient::with_base_url(
            format!("http://{addr}"),
            "cli_test".into(),
            "secret_test".into(),
        );

        let quoted_img = client
            .fetch_quoted_message("om_img_parent")
            .await
            .expect("quoted image message");
        assert_eq!(quoted_img.text, None);
        assert_eq!(quoted_img.image_keys, vec!["img_parent_png"]);

        let quoted_post = client
            .fetch_quoted_message("om_post_parent")
            .await
            .expect("quoted post message");
        assert_eq!(quoted_post.text.as_deref(), Some("日志\n报错详情"));
        assert_eq!(quoted_post.image_keys, vec!["img_post_png"]);

        let att = client
            .download_message_image("om_img_parent", "img_parent_png")
            .await
            .expect("png attachment");
        assert_eq!(att.mime_type, "image/png");
        assert_eq!(att.name.as_deref(), Some("feishu-img_parent_png.png"));
        crate::agent::validate_message("", std::slice::from_ref(&att)).expect("valid attachment");

        // Token expired (code=99991663) triggers refresh & retry automatically.
        let refreshed = client
            .download_message_image("om_img_parent", "img_refresh_png")
            .await
            .expect("refreshed attachment");
        assert_eq!(refreshed.mime_type, "image/png");
        assert_eq!(state.token_calls.load(Ordering::SeqCst), 2);

        // Permission error surfaces im:resource hint cleanly.
        let perm_err = client
            .download_message_image("om_img_parent", "img_forbidden")
            .await
            .unwrap_err()
            .to_string();
        assert!(perm_err.contains("im:resource"), "err was: {perm_err}");

        // Non-image payload is rejected by magic bytes check.
        let bad_err = client
            .download_message_image("om_img_parent", "img_bad_bytes")
            .await
            .unwrap_err()
            .to_string();
        assert!(bad_err.contains("PNG"), "err was: {bad_err}");

        // Unsafe path segments fail fast before making requests.
        assert!(client.fetch_quoted_message("../etc").await.is_none());
        assert!(
            client
                .download_message_image("om_1", "../secret")
                .await
                .is_err()
        );

        server_task.abort();
    }

    #[test]
    fn strip_bot_mentions_preserves_newlines_and_splits_markdown_chunks() {
        let stripped = strip_bot_mentions(
            "@ProsperoBot 第一行  @ProsperoBot\n  第二行保留缩进\n\n第三行",
            &[],
            Some("ou_bot"),
            Some("ProsperoBot"),
        );
        assert_eq!(stripped, "第一行\n  第二行保留缩进\n\n第三行");

        let long_text = "第一段。\n\n第二段非常长需要拆分测试。\n\n第三段收尾。";
        let chunks = split_markdown_chunks(long_text, 24);
        assert!(chunks.len() >= 2);
        for chunk in &chunks {
            assert!(chunk.chars().count() <= 24);
        }
        assert!(chunks.join("\n\n").contains("第三段收尾"));
    }

    #[test]
    fn dedupe_cache_and_reconnect_backoff_behave_consistently() {
        let mut cache = DedupeCache::default();
        assert!(cache.insert_event_and_message("evt_1", "om_1"));
        assert!(!cache.insert_event_and_message("evt_1", "om_2"));
        assert!(!cache.insert_event_and_message("evt_2", "om_1"));

        let d0 = reconnect_delay(0, Some(5), Some(1));
        assert!(d0 >= Duration::from_secs(5));
        let d3 = reconnect_delay(3, None, Some(1));
        assert!(d3 >= Duration::from_secs(8));
    }
}
