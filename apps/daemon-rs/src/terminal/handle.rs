use super::*;

#[derive(Clone)]
pub(crate) enum Handle {
    Local(Terminal),
    Hosted(host::Host),
}
impl Handle {
    pub fn local(&self) -> Option<Terminal> {
        match self {
            Self::Local(t) => Some(t.clone()),
            _ => None,
        }
    }
    pub fn host(&self) -> Option<host::Host> {
        match self {
            Self::Hosted(h) => Some(h.clone()),
            _ => None,
        }
    }
    pub fn lost(&self) -> bool {
        matches!(self, Self::Hosted(h) if host::owner_alive(&h.directory).is_ok_and(|alive| !alive))
    }
    pub fn hosted(&self) -> bool {
        matches!(self, Self::Hosted(_))
    }
    pub async fn read(&self, q: TerminalQuery) -> Result<TerminalPage> {
        match self {
            Self::Local(t) => t.read(q).await,
            Self::Hosted(h) => {
                h.get(&format!(
                    "output?afterSeq={}&waitMs={}",
                    q.after_seq.unwrap_or(0),
                    q.wait_ms.unwrap_or(0)
                ))
                .await
            }
        }
    }
    pub async fn snapshot(&self) -> Result<Option<TerminalSnapshot>> {
        match self {
            Self::Local(t) => {
                let t = t.clone();
                tokio::task::spawn_blocking(move || t.snapshot())
                    .await
                    .map_err(|_| Error::Closed)?
            }
            Self::Hosted(h) => h.reconstruct_scrollback_snapshot(None).await,
        }
    }
    pub async fn checkpoint(&self, after: Option<i64>) -> Result<Option<Archive>> {
        match self {
            Self::Local(t) => {
                let t = t.clone();
                tokio::task::spawn_blocking(move || t.checkpoint(after))
                    .await
                    .map_err(|_| Error::Closed)?
            }
            Self::Hosted(h) => {
                h.get(
                    &after
                        .map(|n| format!("checkpoint?after={n}"))
                        .unwrap_or_else(|| "checkpoint".into()),
                )
                .await
            }
        }
    }
    pub async fn activity(&self) -> Result<TerminalActivity> {
        match self {
            Self::Local(t) => t.activity(),
            Self::Hosted(h) => h.get("activity").await,
        }
    }
    pub async fn reclaim_if_idle_prompt(&self, before: i64) -> Result<bool> {
        match self {
            Self::Local(t) => t.reclaim_if_idle_prompt(before),
            Self::Hosted(h) => {
                // Hosts from an older app version deserialize without the new
                // marker. Do not call an endpoint they do not implement.
                let activity: TerminalActivity = h.get("activity").await?;
                if activity
                    .idle_prompt_since
                    .is_none_or(|since| since >= before)
                {
                    return Ok(false);
                }
                match h.post("reclaim", &before).await {
                    Ok(()) => Ok(true),
                    Err(Error::Conflict) => Ok(false),
                    Err(error) => Err(error),
                }
            }
        }
    }
    pub async fn input(&self, i: TerminalInput) -> Result<()> {
        match self {
            Self::Local(t) => t.input(i).await,
            Self::Hosted(h) => h.post("input", &i).await,
        }
    }
    /// Input from a paired remote device. The stream controller lease only
    /// arbitrates between desktop panes; a phone has no way to acquire it, so
    /// its keystrokes are delivered like tmux would deliver a second client's.
    pub async fn remote_input(&self, i: TerminalInput) -> Result<()> {
        match self {
            Self::Local(t) => t.system_input(i).await,
            Self::Hosted(h) => h.input(i).await,
        }
    }
    pub(crate) async fn phone_size(
        &self,
        owner: &str,
        action: &str,
        size: Option<TerminalSize>,
    ) -> Result<()> {
        match self {
            Self::Local(t) => t.phone_size(owner, action, size).await,
            Self::Hosted(h) => {
                h.post(
                    "phone-size",
                    &serde_json::json!({
                        "owner": owner, "action": action, "size": size
                    }),
                )
                .await
            }
        }
    }

    pub async fn resize(&self, s: TerminalSize) -> Result<()> {
        match self {
            Self::Local(t) => t.resize(s).await,
            Self::Hosted(h) => h.post("resize", &s).await,
        }
    }
    pub async fn stop(&self) -> Result<()> {
        match self {
            Self::Local(t) => {
                t.stop();
                Ok(())
            }
            Self::Hosted(h) => h.post("close", &true).await,
        }
    }
    pub async fn release(&self) -> Result<()> {
        if let Self::Hosted(h) = self {
            h.post("release", &true).await?;
        }
        Ok(())
    }
    pub async fn wait_exited(&self) {
        match self {
            Self::Local(t) => t.wait_exited().await,
            Self::Hosted(h) => while let Ok(false) = h.get::<bool>("exited").await {},
        }
    }
    pub async fn wait_output(&self, seq: i64) {
        match self {
            Self::Local(t) => t.wait_output(seq).await,
            Self::Hosted(_) => {
                let _ = self
                    .read(TerminalQuery {
                        after_seq: Some(seq),
                        wait_ms: Some(5000),
                    })
                    .await;
            }
        }
    }
    pub async fn wait_activity(&self, version: u64, timeout: Duration) {
        match self {
            Self::Local(t) => t.wait_activity(version, timeout).await,
            Self::Hosted(_) => tokio::time::sleep(timeout.min(Duration::from_secs(2))).await,
        }
    }
}
