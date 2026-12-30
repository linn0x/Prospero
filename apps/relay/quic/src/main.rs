//! TLS and two independent ordered streams for each client or host data leg.
//! Admission, one-time tickets, leases and revocation stay in RelayServer.
use futures_util::{SinkExt, StreamExt};
use quinn::{Connection, Endpoint, RecvStream, SendStream, crypto::rustls::QuicServerConfig};
use rustls::pki_types::{CertificateDer, PrivatePkcs8KeyDer};
use std::{
    fs,
    net::IpAddr,
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    sync::Arc,
};
use tokio::{
    net::UnixStream,
    sync::{OwnedSemaphorePermit, Semaphore, mpsc},
    time::{Duration, timeout},
};
use tokio_tungstenite::{
    WebSocketStream, client_async_with_config,
    tungstenite::{Message, client::IntoClientRequest, protocol::WebSocketConfig},
};

#[cfg(feature = "bench-loopback")]
mod loopback;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
type Socket = WebSocketStream<UnixStream>;
type Lane = (SendStream, RecvStream);
const ALPN: &[u8] = b"prospero-relay-v1";
const START: Duration = Duration::from_secs(10);
const STALL: Duration = Duration::from_secs(30);
const FINISH: Duration = Duration::from_millis(500);
const FRAME: usize = 16 << 20;
// Only client.open and stream.accept are valid here. These need under 1 KiB.
const OPEN: usize = 4096;

fn config(chain: Vec<CertificateDer<'static>>, key: Vec<u8>) -> Result<quinn::ServerConfig> {
    let mut tls = rustls::ServerConfig::builder_with_provider(Arc::new(
        rustls::crypto::ring::default_provider(),
    ))
    .with_protocol_versions(&[&rustls::version::TLS13])?
    .with_no_client_auth()
    .with_single_cert(chain, PrivatePkcs8KeyDer::from(key).into())?;
    tls.alpn_protocols = vec![ALPN.into()];
    tls.max_early_data_size = 0;
    let mut config = quinn::ServerConfig::with_crypto(Arc::new(QuicServerConfig::try_from(tls)?));
    let mut transport = quinn::TransportConfig::default();
    transport
        .max_concurrent_bidi_streams(3u32.into())
        .max_concurrent_uni_streams(0u32.into())
        .datagram_receive_buffer_size(None)
        .receive_window((2u32 << 20).into())
        .stream_receive_window((1u32 << 20).into())
        .send_window(1 << 20)
        .max_idle_timeout(Some(Duration::from_secs(45).try_into()?));
    config
        .migration(true)
        .max_incoming(128)
        .transport_config(Arc::new(transport));
    Ok(config)
}

#[tokio::main]
async fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let usage =
        "prospero-relay-quic <ip:port> <socket> <cert.der> <pkcs8.der> [intermediate.der ...]";
    let bind = args.next().ok_or(usage)?.to_str().ok_or(usage)?.parse()?;
    let path = Arc::new(PathBuf::from(args.next().ok_or(usage)?));
    check_dir(&path)?;
    let mut chain = vec![CertificateDer::from(fs::read(args.next().ok_or(usage)?)?)];
    let key = fs::read(args.next().ok_or(usage)?)?;
    for file in args {
        chain.push(CertificateDer::from(fs::read(file)?));
    }
    let config = config(chain, key)?;
    #[cfg(feature = "bench-loopback")]
    let endpoint = if std::env::var("PROSPERO_BENCH_DUAL_LOOPBACK").as_deref() == Ok("1") {
        loopback::bind(config, bind)?
    } else {
        Endpoint::server(config, bind)?
    };
    #[cfg(not(feature = "bench-loopback"))]
    let endpoint = Endpoint::server(config, bind)?;
    println!("listening {}", endpoint.local_addr()?);
    serve(endpoint, path).await;
    Ok(())
}

fn check_dir(path: &Path) -> Result<()> {
    let dir = fs::symlink_metadata(path.parent().ok_or("missing socket directory")?)?;
    // SAFETY: geteuid takes no arguments and has no preconditions.
    if !path.is_absolute()
        || path.as_os_str().len() > 103
        || !dir.is_dir()
        || dir.uid() != unsafe { libc::geteuid() }
        || dir.mode() & 0o777 != 0o700
    {
        return Err("use an absolute socket path inside a private 0700 directory".into());
    }
    Ok(())
}

async fn serve(endpoint: Endpoint, path: Arc<PathBuf>) {
    while let Some(incoming) = endpoint.accept().await {
        // Only send a stateless Retry to an unvalidated address. Reserve
        // connection state and accept TLS only after proof of return path.
        if endpoint.open_connections() >= 512 {
            incoming.ignore();
            continue;
        }
        if !incoming.remote_address_validated() {
            let _ = incoming.retry();
            continue;
        }
        let ip = incoming.remote_address().ip();
        let path = path.clone();
        let Ok(handshake) = incoming.accept() else {
            continue;
        };
        tokio::spawn(async move {
            // Don't print peer errors: WebSocket errors can contain credentials.
            if let Ok(Ok(connection)) = timeout(START, handshake).await {
                let _ = bridge(&connection, &path, ip).await;
                connection.close(0u32.into(), b"closed");
            }
        });
    }
}

async fn lanes(connection: &Connection) -> Result<([Lane; 2], Option<Lane>)> {
    let mut a = connection.accept_bi().await?;
    let mut b = connection.accept_bi().await?;
    let mut x = [0];
    let mut y = [0];
    // Network.framework reserves stream 0 for its connection group, so
    // the first application bytes arrive on 4 and 8. Quinn also presents
    // 0 to accept_bi in that case. Keep it idle for the group's lifetime.
    // A Quinn peer uses streams 0 and 4 and needs no reserved stream.
    let reserved = tokio::select! {
        biased;
        read = a.1.read(&mut x) => {
            if read? != Some(1) { return Err("missing lane".into()); }
            None
        }
        third = connection.accept_bi() => {
            let idle = std::mem::replace(&mut a, third?);
            a.1.read_exact(&mut x).await?;
            Some(idle)
        }
    };
    b.1.read_exact(&mut y).await?;
    let [a, b] = match (x[0], y[0]) {
        (0, 1) => [a, b],
        (1, 0) => [b, a],
        _ => return Err("invalid lane pair".into()),
    };
    a.0.set_priority(10)?;
    Ok(([a, b], reserved))
}

fn lane(msg: &Message) -> Result<usize> {
    match msg {
        Message::Text(_) => Ok(0),
        Message::Binary(data) if matches!(data.first(), Some(0 | 1)) => Ok(data[0] as usize),
        _ => Err("invalid relay frame".into()),
    }
}

async fn read(rx: &mut RecvStream, expected: usize, limit: usize) -> Result<Option<Message>> {
    let mut kind = [0];
    if rx.read(&mut kind).await?.is_none() {
        return Ok(None);
    }
    // Idle time is governed by QUIC. Don't let a partial frame pin a
    // large buffer indefinitely by sending a keepalive every few seconds.
    timeout(STALL, async {
        let mut length = [0; 4];
        rx.read_exact(&mut length).await?;
        let n = u32::from_be_bytes(length) as usize;
        if n == 0 || n > limit || kind[0] > 1 {
            return Err("invalid frame header".into());
        }
        let mut data = vec![0; n];
        rx.read_exact(&mut data).await?;
        let msg = if kind[0] == 0 {
            Message::Text(String::from_utf8(data)?.into())
        } else {
            Message::Binary(data.into())
        };
        if lane(&msg)? != expected {
            return Err("wrong lane".into());
        }
        Ok(Some(msg))
    })
    .await?
}

async fn write(tx: &mut SendStream, msg: Message) -> Result<()> {
    let mut header = [msg.is_binary() as u8; 5];
    header[1..].copy_from_slice(&(msg.len() as u32).to_be_bytes());
    tx.write_all_chunks(&mut [header.to_vec().into(), msg.into_data()])
        .await?;
    Ok(())
}

// Only inspect relay control messages. After ready, every payload is opaque.
async fn admit(
    connection: &Connection,
    (tx, rx): &mut Lane,
    path: &Path,
    ip: IpAddr,
) -> Result<Socket> {
    let first = read(rx, 0, OPEN).await?.ok_or("missing control")?;
    let open: serde_json::Value = serde_json::from_str(first.to_text()?)?;
    let url = match open["type"].as_str() {
        Some("client.open") => "ws://localhost/v1/client",
        Some("stream.accept") => "ws://localhost/v1/stream",
        _ => return Err("unexpected control".into()),
    };
    let mut request = url.into_client_request()?;
    request
        .headers_mut()
        .insert("x-prospero-source-ip", ip.to_string().parse()?);
    let unix = UnixStream::connect(path).await?;
    // SAFETY: geteuid takes no arguments and has no preconditions.
    if unix.peer_cred()?.uid() != unsafe { libc::geteuid() } {
        return Err("wrong relay owner".into());
    }
    let cfg = WebSocketConfig::default()
        .read_buffer_size(8192)
        .write_buffer_size(0)
        .max_frame_size(Some(FRAME))
        .max_message_size(Some(FRAME));
    let (mut ws, _) = client_async_with_config(request, unix, Some(cfg)).await?;
    ws.send(first).await?;
    while let Some(msg) = ws.next().await {
        let msg = msg?;
        let control: serde_json::Value = serde_json::from_str(msg.to_text()?)?;
        write(tx, msg).await?;
        match control["type"].as_str() {
            Some("stream.ready") => return Ok(ws),
            Some("client.status") => continue,
            _ => {
                // A QUIC ACK can precede delivery to the application on Apple
                // platforms. Let the peer read its rejection before closing.
                tx.finish()?;
                let _ = timeout(FINISH, connection.closed()).await;
                break;
            }
        }
    }
    Err("admission failed".into())
}

type Queued = (Message, OwnedSemaphorePermit);

async fn drain(mut rx: mpsc::Receiver<Queued>, mut tx: SendStream) -> Result<()> {
    while let Some((msg, _budget)) = rx.recv().await {
        timeout(STALL, write(&mut tx, msg)).await??;
    }
    tx.finish()?;
    Ok(())
}

async fn receive(mut rx: RecvStream, index: usize, out: mpsc::Sender<Message>) -> Result<()> {
    while let Some(msg) = read(&mut rx, index, FRAME).await? {
        timeout(STALL, out.send(msg)).await??;
    }
    Ok(())
}

// A clean FIN on an idle lane can arrive before the final encrypted
// reply on the other one. Keep both readers alive until the pair ends.
async fn from_quic(
    a: RecvStream,
    b: RecvStream,
    mut sink: futures_util::stream::SplitSink<Socket, Message>,
) -> Result<()> {
    let (out, mut queue) = mpsc::channel(1);
    let readers = async move {
        let a = receive(a, 0, out.clone());
        let b = receive(b, 1, out);
        tokio::pin!(a, b);
        tokio::select! {
            done = &mut a => { done?; timeout(FINISH, b).await? }
            done = &mut b => { done?; timeout(FINISH, a).await? }
        }
    };
    tokio::try_join!(readers, async {
        while let Some(msg) = queue.recv().await {
            timeout(STALL, sink.send(msg)).await??;
        }
        timeout(FINISH, sink.close()).await??;
        Ok(())
    })?;
    Ok(())
}

async fn bridge(connection: &Connection, path: &Path, ip: IpAddr) -> Result<()> {
    let ([mut a, b], _reserved) = timeout(START, lanes(connection)).await??;
    let ws = tokio::select! {
        _ = connection.closed() => return Ok(()),
        result = timeout(STALL, admit(connection, &mut a, path, ip)) => result??,
    };
    let (sink, mut stream) = ws.split();
    let (fast, interactive) = mpsc::channel(512);
    let (slow, bulk) = mpsc::channel(512);
    let lanes = [fast, slow];
    let budget = Arc::new(Semaphore::new(32 << 20));
    // Keep both network reads and writes independent. A slow reader must
    // never block revocation or an echo behind an unfinished bulk write.
    // Exceeding either cap closes the pair instead of dropping ciphertext.
    let writers = async {
        tokio::try_join!(drain(interactive, a.0), drain(bulk, b.0))?;
        Ok(())
    };
    let readers = from_quic(a.1, b.1, sink);
    tokio::pin!(writers, readers);
    loop {
        let msg = tokio::select! {
            result = &mut readers => return result,
            result = &mut writers => return result,
            msg = stream.next() => msg.ok_or("socket closed")??,
        };
        if let Message::Close(close) = msg {
            let code = close.map_or(1000, |frame| u16::from(frame.code));
            if code == 1000 {
                drop(lanes);
                let _ = timeout(FINISH, async {
                    writers.await?;
                    connection.closed().await;
                    Result::Ok(())
                })
                .await;
            }
            connection.close(code.into(), b"relay closed");
            return Ok(());
        }
        let target = &lanes[lane(&msg)?];
        let permit = budget.clone().try_acquire_many_owned(msg.len() as u32)?;
        target.try_send((msg, permit))?;
    }
}

#[cfg(test)]
mod tests;
