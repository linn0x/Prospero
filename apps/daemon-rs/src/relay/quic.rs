//! QUIC carries only admitted data streams. The existing host WS still owns
//! the route, device sync and offers. Dropping it cancels all these futures.

use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use quinn::crypto::rustls::{HandshakeData, QuicClientConfig};
use quinn::{Endpoint, RecvStream, SendStream};
use tokio::io::{AsyncRead, AsyncReadExt};
use tokio::sync::{Notify, OnceCell, OwnedSemaphorePermit, Semaphore, mpsc, watch};
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::{
    Message, client::IntoClientRequest, handshake::client::Request,
};
use url::Url;

use super::{
    MAX_RELAY_CONTROL_FRAME_BYTES, MAX_RELAY_DATA_FRAME_BYTES, RELAY_HOST_PATH,
    RELAY_PROXY_STALL_TIMEOUT as STALL, RelayDataStream, RelayStreamOffer, connect_relay_socket,
    is_loopback_host, relay_endpoint, require_stream_ready, stream_accept_frame,
};
use crate::error::{Error, Result};

const ALPN: &[u8] = b"prospero-relay-v1";
const SETUP: Duration = Duration::from_millis(1500);
const BENCH_CERT: &str = "PROSPERO_BENCH_QUIC_CERT";

pub(super) fn host_request(url: &str) -> Result<Request> {
    let mut request = relay_endpoint(url, RELAY_HOST_PATH)?
        .into_client_request()
        .map_err(|_| Error::Invalid("invalid relay request".into()))?;
    if request.uri().scheme_str() == Some("wss") || std::env::var_os(BENCH_CERT).is_some() {
        request
            .headers_mut()
            .insert("x-prospero-quic", "1".parse().unwrap());
    }
    Ok(request)
}

// Reuse TLS session state and the UDP socket only within this host session.
// Use the exact IP and port of the authenticated WS. An offer can never
// redirect the one-use ticket to another host, nor change the TLS identity.
#[derive(Clone)]
pub(super) struct Dialer {
    peer: Option<SocketAddr>,
    endpoint: Arc<OnceCell<Endpoint>>,
}

impl Dialer {
    pub(super) fn new(control: &RelayDataStream) -> Self {
        Self {
            peer: control.get_ref().get_ref().peer_addr().ok(),
            endpoint: Arc::default(),
        }
    }

    pub(super) async fn proxy(
        &self,
        url: &str,
        offer: RelayStreamOffer,
        local_url: String,
        mut stopping: watch::Receiver<bool>,
    ) -> Result<()> {
        let (interactive, bulk, commands, mut unused) = timeout(SETUP, self.open(url, offer))
            .await
            .map_err(|_| Error::Timeout)??;
        let local = connect_relay_socket(local_url, MAX_RELAY_DATA_FRAME_BYTES, SETUP).await?;
        let (sink, source) = local.split();
        let (keys, key_rx) = mpsc::channel(128);
        let (pages, page_rx) = mpsc::channel(128);
        let flush = Notify::new();
        let mut byte = [0];
        let writes = async move {
            tokio::try_join!(write_lane(interactive, key_rx), write_lane(bulk, page_rx))?;
            Ok(())
        };
        tokio::pin!(writes);
        // All phone commands are ordered, including the handoff ping. Accept
        // no input from the bulk stream, including a second control frame.
        tokio::select! {
            result = forward_commands(commands, sink, &flush) => return result,
            result = dispatch(source, [keys, pages], &flush) => result?,
            result = &mut writes => return result,
            // An idle FIN can precede the last command. The command reader
            // owns EOF; receiving even one byte on this lane is a violation.
            Ok(Some(_)) = unused.read(&mut byte) => return Err(Error::Invalid("bulk input".into())),
            _ = stopping.wait_for(|stop| *stop) => return Ok(()),
        }
        // The local daemon can send its encrypted rejection immediately
        // before Close. Stop accepting input but give both lane FINs a
        // bounded chance to follow their last replies to the relay.
        timeout(Duration::from_millis(500), writes)
            .await
            .map_err(|_| Error::Timeout)?
    }

    async fn open(
        &self,
        url: &str,
        offer: RelayStreamOffer,
    ) -> Result<(SendStream, SendStream, RecvStream, RecvStream)> {
        let peer = self.peer.ok_or(Error::Closed)?;
        let url = Url::parse(url).map_err(|_| Error::Invalid("invalid relay URL".into()))?;
        let name = url
            .host_str()
            .ok_or(Error::Closed)?
            .trim_matches(['[', ']']);
        let endpoint = self
            .endpoint
            .get_or_try_init(|| client_endpoint(&url, peer))
            .await?;
        // No 0-RTT. Wait for proof of the configured server's identity and
        // the exact application protocol before sending stream.accept.
        let conn = endpoint
            .connect(peer, name)
            .map_err(|_| Error::Invalid("bad QUIC endpoint".into()))?
            .await
            .map_err(|_| Error::Invalid("QUIC handshake failed".into()))?;
        let negotiated = conn
            .handshake_data()
            .and_then(|h| h.downcast::<HandshakeData>().ok());
        if negotiated.as_ref().and_then(|h| h.protocol.as_deref()) != Some(ALPN) {
            return Err(Error::Invalid("unexpected QUIC protocol".into()));
        }
        let (mut keys, mut commands) = conn.open_bi().await.map_err(|_| Error::Closed)?;
        let (mut pages, unused) = conn.open_bi().await.map_err(|_| Error::Closed)?;
        keys.set_priority(10).map_err(|_| Error::Closed)?;
        keys.write_all(&[0]).await.map_err(|_| Error::Closed)?;
        pages.write_all(&[1]).await.map_err(|_| Error::Closed)?;
        let accept = stream_accept_frame(&offer.stream_id, &offer.ticket)?;
        write_frame(&mut keys, Message::text(serde_json::to_string(&accept)?)).await?;
        require_stream_ready(
            read_frame(&mut commands, MAX_RELAY_CONTROL_FRAME_BYTES)
                .await?
                .ok_or(Error::Closed)?,
            &offer.stream_id,
        )?;
        Ok((keys, pages, commands, unused))
    }
}

async fn client_endpoint(url: &Url, peer: SocketAddr) -> Result<Endpoint> {
    let mut roots = rustls::RootCertStore::empty();
    if url.scheme() == "wss" {
        // Same root set as the daemon's WSS client. Never consult the
        // benchmark environment variable on this path.
        roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    } else if url.scheme() == "ws"
        && peer.ip().is_loopback()
        && is_loopback_host(url.host_str().unwrap_or_default())
    {
        let path = std::env::var_os(BENCH_CERT).ok_or(Error::Forbidden)?;
        let cert = tokio::fs::read(path).await?;
        roots
            .add(cert.into())
            .map_err(|_| Error::Invalid("invalid loopback certificate".into()))?;
    } else {
        return Err(Error::Forbidden);
    }
    let mut tls = rustls::ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::ring::default_provider(),
    ))
    .with_protocol_versions(&[&rustls::version::TLS13])
    .map_err(|_| Error::Invalid("QUIC TLS configuration".into()))?
    .with_root_certificates(roots)
    .with_no_client_auth();
    tls.alpn_protocols = vec![ALPN.to_vec()];
    let tls = QuicClientConfig::try_from(tls)
        .map_err(|_| Error::Invalid("QUIC TLS configuration".into()))?;
    let mut config = quinn::ClientConfig::new(Arc::new(tls));
    let mut transport = quinn::TransportConfig::default();
    transport
        .max_concurrent_bidi_streams(0u32.into())
        .max_concurrent_uni_streams(0u32.into())
        .datagram_receive_buffer_size(None)
        .stream_receive_window((1u32 << 20).into())
        .receive_window((2u32 << 20).into())
        .send_window(4 << 20)
        .max_idle_timeout(Some(quinn::VarInt::from_u32(6_000).into()))
        .keep_alive_interval(Some(Duration::from_secs(2)));
    config.transport_config(Arc::new(transport));
    let bind = match (peer.is_ipv4(), peer.ip().is_loopback()) {
        (true, true) => SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
        (true, false) => SocketAddr::from((Ipv4Addr::UNSPECIFIED, 0)),
        (false, true) => SocketAddr::from((Ipv6Addr::LOCALHOST, 0)),
        (false, false) => SocketAddr::from((Ipv6Addr::UNSPECIFIED, 0)),
    };
    let mut endpoint = Endpoint::client(bind)?;
    endpoint.set_default_client_config(config);
    Ok(endpoint)
}

async fn read_frame(input: &mut (impl AsyncRead + Unpin), limit: usize) -> Result<Option<Message>> {
    let mut kind = [0];
    if input.read(&mut kind).await.map_err(|_| Error::Closed)? == 0 {
        return Ok(None);
    }
    let [kind] = kind;
    timeout(STALL, async {
        let n = input.read_u32().await.map_err(|_| Error::Closed)? as usize;
        if kind > 1 || n == 0 || n > limit {
            return Err(Error::Invalid("invalid QUIC frame header".into()));
        }
        let mut data = vec![0; n];
        input
            .read_exact(&mut data)
            .await
            .map_err(|_| Error::Closed)?;
        match kind {
            0 => String::from_utf8(data)
                .map(Message::text)
                .map_err(|_| Error::Invalid("invalid QUIC text".into())),
            1 if data[0] == 0 => Ok(Message::binary(data)),
            _ => Err(Error::Invalid("invalid QUIC command lane".into())),
        }
    })
    .await
    .map_err(|_| Error::Timeout)?
    .map(Some)
}

async fn write_frame(output: &mut SendStream, frame: Message) -> Result<()> {
    let mut header = [0u8; 5];
    header[0] = u8::from(frame.is_binary());
    header[1..].copy_from_slice(&(frame.len() as u32).to_be_bytes());
    output
        .write_all_chunks(&mut [header.to_vec().into(), frame.into_data()])
        .await
        .map_err(|_| Error::Closed)
}

async fn forward_commands(
    mut commands: RecvStream,
    mut sink: futures_util::stream::SplitSink<RelayDataStream, Message>,
    flush: &Notify,
) -> Result<()> {
    loop {
        // read_exact cannot be cancelled partway through a frame to flush a Pong.
        let frame = read_frame(&mut commands, MAX_RELAY_DATA_FRAME_BYTES);
        tokio::pin!(frame);
        let msg = loop {
            tokio::select! {
                msg = &mut frame => break msg?,
                _ = flush.notified() => timeout(STALL, sink.flush()).await
                    .map_err(|_| Error::Timeout)?.map_err(|_| Error::Closed)?,
            }
        };
        let Some(msg) = msg else { return Ok(()) };
        timeout(STALL, sink.send(msg))
            .await
            .map_err(|_| Error::Timeout)?
            .map_err(|_| Error::Closed)?;
    }
}

type Pending = (Message, OwnedSemaphorePermit);

async fn dispatch(
    mut source: futures_util::stream::SplitStream<RelayDataStream>,
    lanes: [mpsc::Sender<Pending>; 2],
    flush: &Notify,
) -> Result<()> {
    let budget = Arc::new(Semaphore::new(2 * MAX_RELAY_DATA_FRAME_BYTES));
    while let Some(frame) = source.next().await {
        let frame = frame.map_err(|_| Error::Closed)?;
        let lane = match &frame {
            Message::Text(_) => 0,
            Message::Binary(data) => match data.first() {
                Some(0) => 0,
                Some(1) => 1,
                _ => return Err(Error::Invalid("invalid QUIC output lane".into())),
            },
            Message::Ping(_) => {
                flush.notify_one();
                continue;
            }
            Message::Pong(_) => continue,
            Message::Close(_) => return Ok(()),
            _ => return Err(Error::Closed),
        };
        // A bounded backlog per lane lets a key pass even when a chat page
        // is waiting for flow control. Never skip a queued encrypted frame.
        let permit = budget
            .clone()
            .try_acquire_many_owned(frame.len() as u32)
            .map_err(|_| Error::Busy)?;
        lanes[lane]
            .try_send((frame, permit))
            .map_err(|_| Error::Busy)?;
    }
    Err(Error::Closed)
}

async fn write_lane(mut output: SendStream, mut queue: mpsc::Receiver<Pending>) -> Result<()> {
    while let Some((frame, _permit)) = queue.recv().await {
        timeout(STALL, write_frame(&mut output, frame))
            .await
            .map_err(|_| Error::Timeout)??;
    }
    output.finish().map_err(|_| Error::Closed)?;
    let _ = output.stopped().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::relay::parse_stream_offer;
    use serde_json::json;

    #[test]
    fn only_explicit_quic_offers_select_udp() {
        let request = host_request("wss://relay.example.invalid/root").unwrap();
        assert_eq!(request.uri().path(), "/v1/host");
        assert_eq!(request.headers()["x-prospero-quic"], "1");
        assert!(host_request("ws://relay.example.invalid").is_err());
        let mut control = json!({
            "type":"stream.offer", "v":1, "streamId":"stream-0123456789",
            "deviceId":"device-0123456789", "ticket":"ticket-0123456789", "expiresAt":1
        });
        assert!(!parse_stream_offer(&control).unwrap().quic);
        control["quic"] = true.into();
        assert!(parse_stream_offer(&control).unwrap().quic);
        control["quic"] = "true".into();
        assert!(parse_stream_offer(&control).is_err());
        let reply = Message::text(r#"{"type":"stream.ready","v":1,"streamId":"other"}"#);
        assert!(require_stream_ready(reply, "stream-0123456789").is_err());
    }

    #[tokio::test]
    async fn loopback_trust_requires_both_local_peer_and_local_url() {
        let remote = "192.0.2.1:443".parse().unwrap();
        let local = "127.0.0.1:443".parse().unwrap();
        let url = Url::parse("ws://127.0.0.1").unwrap();
        assert!(matches!(
            client_endpoint(&url, remote).await,
            Err(Error::Forbidden)
        ));
        let url = Url::parse("ws://relay.example.invalid").unwrap();
        assert!(matches!(
            client_endpoint(&url, local).await,
            Err(Error::Forbidden)
        ));
        let url = Url::parse("wss://relay.example.invalid").unwrap();
        let endpoint = client_endpoint(&url, local).await.unwrap();
        assert!(endpoint.local_addr().unwrap().ip().is_loopback());
    }

    #[tokio::test]
    async fn framed_commands_are_bounded_and_cannot_arrive_on_the_bulk_lane() {
        let mut bytes = &[0, 0, 0, 0, 2, b'h', b'i', 1, 0, 0, 0, 2, 0, 255][..];
        assert_eq!(
            read_frame(&mut bytes, 2).await.unwrap(),
            Some(Message::text("hi"))
        );
        assert_eq!(
            read_frame(&mut bytes, 2).await.unwrap(),
            Some(Message::binary(vec![0, 255]))
        );
        assert!(bytes.is_empty());
        assert_eq!(read_frame(&mut bytes, 2).await.unwrap(), None);
        for mut bad in [
            &[0, 0, 0, 0, 0][..],
            &[1, 0, 0, 0, 3, 0, 0, 0],
            &[1, 0, 0, 0, 2, 1, 0],
            &[2, 0, 0, 0, 1, 0],
            &[0, 0, 0, 0, 1, 255],
            &[1, 0, 0, 0, 2, 0],
        ] {
            assert!(read_frame(&mut bad, 2).await.is_err());
        }
    }

    #[tokio::test]
    async fn paused_bulk_writer_does_not_delay_echo_or_change_lane_order() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}", listener.local_addr().unwrap());
        let local = tokio::spawn(async move {
            let (tcp, _) = listener.accept().await.unwrap();
            let mut ws = tokio_tungstenite::accept_async(tcp).await.unwrap();
            for bytes in [vec![1, 1], vec![1, 2], vec![0, 3]] {
                ws.send(Message::binary(bytes)).await.unwrap();
            }
            ws.close(None).await.unwrap();
        });
        let socket = connect_relay_socket(url, MAX_RELAY_DATA_FRAME_BYTES, SETUP)
            .await
            .unwrap();
        let (_sink, stream) = socket.split();
        let (keys, mut echo) = mpsc::channel(1);
        let (pages, mut bulk) = mpsc::channel(2);
        timeout(SETUP, dispatch(stream, [keys, pages], &Notify::new()))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(echo.recv().await.unwrap().0, Message::binary(vec![0, 3]));
        assert_eq!(bulk.recv().await.unwrap().0, Message::binary(vec![1, 1]));
        assert_eq!(bulk.recv().await.unwrap().0, Message::binary(vec![1, 2]));
        local.await.unwrap();
    }
}
