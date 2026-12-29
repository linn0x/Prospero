//! A blocked screen write must not also block the user's interrupt.
use super::{Error, Message, Result, WS_MAX_PAYLOAD, WebSocket};
use futures_util::{Sink, SinkExt, Stream};
use std::pin::Pin;
use std::task::Poll;
use tokio::time::{Duration, Instant};

// A single snapshot can be large, and a chat update can include hundreds
// of frames. Bound the extra replies a peer can request while not reading.
const MAX_PENDING: usize = 1024;
const WRITE_TIMEOUT: Duration = Duration::from_secs(30);

pub(super) struct RemoteSocket {
    pub(super) inner: WebSocket,
    flush_by: Option<Instant>,
    pending: std::collections::VecDeque<(Message, usize)>,
    pending_bytes: usize,
    failed: bool,
}

impl RemoteSocket {
    pub(super) fn new(inner: WebSocket) -> Self {
        Self {
            inner,
            flush_by: None,
            pending: Default::default(),
            pending_bytes: 0,
            failed: false,
        }
    }

    pub(super) fn writable(&self) -> bool {
        self.flush_by.is_none()
    }

    // The caller seals once, in command order. Only the front frame may
    // occupy the socket. Additional replies keep their ciphertext and FIFO
    // position. Overflow is fatal since skipping a nonce would desync peers.
    pub(super) async fn enqueue(&mut self, frame: Message) -> Result<()> {
        let size = match &frame {
            Message::Text(text) => text.len(),
            Message::Binary(bytes) => bytes.len(),
            _ => return Err(Error::Closed),
        };
        if self.failed
            || self.pending.len() >= MAX_PENDING
            || size > WS_MAX_PAYLOAD - self.pending_bytes
        {
            self.failed = true;
            return Err(Error::Closed);
        }
        if self.writable() {
            if self.inner.feed(frame).await.is_err() {
                self.failed = true;
                return Err(Error::Closed);
            }
            self.flush_by = Some(Instant::now() + WRITE_TIMEOUT);
        } else {
            self.pending_bytes += size;
            self.pending.push_back((frame, size));
        }
        Ok(())
    }

    // One socket, one writer. While a flush is pending, keep polling reads
    // and let the normal authentication, revocation and dispatch path run.
    pub(super) async fn next_event(&mut self) -> Result<Option<Message>> {
        if self.failed {
            return Err(Error::Closed);
        }
        let Some(end) = self.flush_by else {
            return self
                .inner
                .recv()
                .await
                .ok_or(Error::Closed)?
                .map(Some)
                .map_err(|_| Error::Closed);
        };
        if Instant::now() >= end {
            return Err(Error::Timeout);
        }
        let event = std::future::poll_fn(|cx| {
            let mut ws = Pin::new(&mut self.inner);
            let flushed = match ws.as_mut().poll_flush(cx) {
                Poll::Ready(Ok(())) if !self.pending.is_empty() => match ws.as_mut().poll_ready(cx)
                {
                    Poll::Ready(Ok(())) => true,
                    Poll::Ready(Err(_)) => return Poll::Ready(Err(Error::Closed)),
                    Poll::Pending => false,
                },
                Poll::Ready(Ok(())) => true,
                Poll::Ready(Err(_)) => return Poll::Ready(Err(Error::Closed)),
                Poll::Pending => false,
            };
            // Even when every write is immediately ready, check for input
            // between frames rather than draining an entire chat update.
            match ws.poll_next(cx) {
                Poll::Ready(Some(Ok(frame))) => Poll::Ready(Ok((flushed, Some(frame)))),
                Poll::Ready(_) => Poll::Ready(Err(Error::Closed)),
                Poll::Pending if flushed => Poll::Ready(Ok((true, None))),
                Poll::Pending => Poll::Pending,
            }
        });
        let (flushed, incoming) = tokio::time::timeout_at(end, event)
            .await
            .map_err(|_| Error::Timeout)??;
        if flushed {
            self.flush_by = None;
            // This future is selected against revocation. No cancellation
            // point between removing a frame and giving it to the ready sink.
            if let Some((frame, size)) = self.pending.pop_front() {
                self.pending_bytes -= size;
                Pin::new(&mut self.inner)
                    .start_send(frame)
                    .map_err(|_| Error::Closed)?;
                self.flush_by = Some(Instant::now() + WRITE_TIMEOUT);
            }
        }
        Ok(incoming)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{Router, extract::ws::WebSocketUpgrade, routing::get};
    use futures_util::StreamExt;
    use tokio::time::timeout;
    use tokio_tungstenite::tungstenite::Message as PeerMessage;

    #[tokio::test]
    async fn stalled_writes_preserve_incoming_keys_and_reply_order() {
        let (tx, mut rx) = tokio::sync::mpsc::channel(1);
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let router = Router::new().route(
            "/",
            get(move |ws: WebSocketUpgrade| async move {
                ws.on_upgrade(move |socket| async move {
                    let _ = tx.send(socket).await;
                })
            }),
        );
        let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
        let (mut peer, _) =
            tokio_tungstenite::connect_async_with_config(format!("ws://{addr}/"), None, true)
                .await
                .unwrap();
        let mut socket = RemoteSocket::new(rx.recv().await.unwrap());
        server.abort();

        // Deliberately don't drain the bulk frame until the key arrives.
        let page = vec![0x88; 8 << 20];
        socket.enqueue(Message::binary(page.clone())).await.unwrap();
        socket.enqueue(Message::text("size")).await.unwrap();
        socket.enqueue(Message::text("pong")).await.unwrap();
        peer.send(PeerMessage::binary(vec![3])).await.unwrap();
        timeout(Duration::from_secs(5), async {
            loop {
                if let Some(input) = socket.next_event().await.unwrap() {
                    assert_eq!(input.into_data().as_ref(), &[3]);
                    break;
                }
            }
            let write = async {
                while !socket.writable() {
                    assert!(socket.next_event().await.unwrap().is_none());
                }
                assert_eq!(socket.pending_bytes, 0);
            };
            let read = async {
                let payload = peer.next().await.unwrap().unwrap().into_data();
                assert!(payload.as_ref() == page);
                for expected in ["size", "pong"] {
                    assert_eq!(
                        peer.next().await.unwrap().unwrap().to_text().unwrap(),
                        expected
                    );
                }
            };
            tokio::join!(write, read);
        })
        .await
        .unwrap();

        // Already received input must be picked up while a backlog of
        // small replies is draining too, even if TCP is now writable.
        for _ in 0..256 {
            socket.enqueue(Message::text("reply")).await.unwrap();
        }
        peer.send(PeerMessage::binary(vec![3])).await.unwrap();
        tokio::time::sleep(Duration::from_millis(10)).await;
        let mut frames = 0;
        while socket.next_event().await.unwrap().is_none() {
            frames += 1;
        }
        assert!(frames < 256);
        while !socket.writable() {
            socket.next_event().await.unwrap();
        }

        // Failing closed is essential. Dropping one sealed reply and then
        // continuing would break the peer's implicit nonce sequence.
        socket.enqueue(Message::text("first")).await.unwrap();
        let full = Message::binary(vec![0; WS_MAX_PAYLOAD]);
        socket.enqueue(full).await.unwrap();
        assert!(socket.enqueue(Message::text("excess")).await.is_err());
        assert!(socket.next_event().await.is_err());
    }
}
