use super::*;
use quinn::crypto::rustls::QuicClientConfig;
use std::{
    net::{Ipv4Addr, SocketAddr},
    os::unix::fs::DirBuilderExt,
    process::Command,
    sync::atomic::{AtomicUsize, Ordering},
};
use tokio::net::UnixListener;
use tokio_tungstenite::{
    accept_hdr_async,
    tungstenite::handshake::server::{Request, Response},
};

const LOCAL: (Ipv4Addr, u16) = (Ipv4Addr::LOCALHOST, 0);
struct TestDir(PathBuf);

impl TestDir {
    fn openssl(&self, args: &[&str]) -> Result<()> {
        let output = Command::new("openssl")
            .args(args)
            .current_dir(&self.0)
            .output()?;
        assert!(output.status.success(), "openssl fixture failed");
        Ok(())
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

// No static key or trust-store access: issue a new local leaf in a
// private temporary directory for each test server.
async fn setup() -> Result<(Endpoint, SocketAddr, UnixListener, TestDir)> {
    // A clock tick can be shared by several parallel test workers.
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    let index = NEXT.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!("q{}-{index}", std::process::id()));
    fs::DirBuilder::new().mode(0o700).create(&path)?;
    let dir = TestDir(path);
    fs::write(
        dir.0.join("test.cnf"),
        "[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=DNS:localhost\nbasicConstraints=critical,CA:FALSE\nextendedKeyUsage=serverAuth\n",
    )?;
    dir.openssl(&[
        "req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes", "-days", "1", "-config",
        "test.cnf", "-keyout", "key.pem", "-outform", "DER", "-out", "cert.der",
    ])?;
    dir.openssl(&[
        "pkcs8", "-topk8", "-nocrypt", "-in", "key.pem", "-outform", "DER", "-out", "key.der",
    ])?;
    let cert = CertificateDer::from(fs::read(dir.0.join("cert.der"))?);
    let server = config(vec![cert.clone()], fs::read(dir.0.join("key.der"))?)?;
    #[cfg(feature = "bench-loopback")]
    let endpoint = loopback::bind(server, LOCAL.into())?;
    #[cfg(not(feature = "bench-loopback"))]
    let endpoint = Endpoint::server(server, LOCAL.into())?;
    let target = endpoint.local_addr()?;
    let socket = dir.0.join("s");
    check_dir(&socket)?;
    let listener = UnixListener::bind(&socket)?;
    tokio::spawn(serve(endpoint, Arc::new(socket)));
    let mut roots = rustls::RootCertStore::empty();
    roots.add(cert)?;
    let mut tls = rustls::ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::ring::default_provider(),
    ))
    .with_protocol_versions(&[&rustls::version::TLS13])?
    .with_root_certificates(roots)
    .with_no_client_auth();
    tls.alpn_protocols = vec![ALPN.into()];
    let mut config = quinn::ClientConfig::new(Arc::new(QuicClientConfig::try_from(tls)?));
    let mut transport = quinn::TransportConfig::default();
    transport
        .receive_window((64u32 << 10).into())
        .stream_receive_window((16u32 << 10).into());
    config.transport_config(Arc::new(transport));
    let mut client = Endpoint::client(LOCAL.into())?;
    client.set_default_client_config(config);
    Ok((client, target, listener, dir))
}

async fn admit_test(
    c: &Connection,
    listener: &UnixListener,
    phone: bool,
) -> Result<(Lane, Lane, Socket)> {
    let mut a = c.open_bi().await?;
    let mut b = c.open_bi().await?;
    a.0.write_all(&[0]).await?;
    b.0.write_all(&[1]).await?;
    let hello = Message::text(if phone {
        r#"{"type":"client.open"}"#
    } else {
        r#"{"type":"stream.accept"}"#
    });
    write(&mut a.0, hello.clone()).await?;
    let (unix, _) = listener.accept().await?;
    let mut ws = accept_hdr_async(unix, move |req: &Request, response: Response| {
        assert_eq!(
            req.uri().path(),
            if phone { "/v1/client" } else { "/v1/stream" }
        );
        assert_eq!(req.headers()["x-prospero-source-ip"], "127.0.0.1");
        Ok(response)
    })
    .await?;
    assert_eq!(ws.next().await.unwrap()?, hello);
    if phone {
        ws.send(Message::text(r#"{"type":"client.status"}"#))
            .await?;
    }
    ws.send(Message::text(r#"{"type":"stream.ready"}"#)).await?;
    if phone {
        assert_eq!(
            read(&mut a.1, 0, FRAME).await?,
            Some(Message::text(r#"{"type":"client.status"}"#))
        );
    }
    assert_eq!(
        read(&mut a.1, 0, FRAME).await?,
        Some(Message::text(r#"{"type":"stream.ready"}"#))
    );
    Ok((a, b, ws))
}

#[tokio::test]
async fn both_lane_layouts_and_independent_delivery() -> Result<()> {
    let (client, addr, listener, _dir) = setup().await?;
    timeout(START, async {
        for phone in [true, false] {
            let c = client.connect(addr, "localhost")?.await?;
            let _reserved = if phone {
                Some(c.open_bi().await?)
            } else {
                None
            };
            let (mut a, mut b, mut ws) = admit_test(&c, &listener, phone).await?;
            let key = Message::binary(vec![0, 0xff, 42]);
            let bulk = Message::binary(vec![1; 300_000]);
            // The bulk write cannot finish while we withhold its credit.
            ws.send(bulk.clone()).await?;
            ws.send(key.clone()).await?;
            assert_eq!(read(&mut a.1, 0, FRAME).await?, Some(key.clone()));
            assert_eq!(read(&mut b.1, 1, FRAME).await?, Some(bulk));
            // A partial upload must not block input on the other lane.
            b.0.write_all(&[1, 0, 0, 0, 2, 1]).await?;
            write(&mut a.0, key.clone()).await?;
            assert_eq!(ws.next().await.unwrap()?, key);
            a.0.finish()?;
            b.0.write_all(&[99]).await?;
            b.0.finish()?;
            assert_eq!(ws.next().await.unwrap()?, Message::binary(vec![1, 99]));
            assert!(ws.next().await.unwrap()?.is_close());
        }
        Result::Ok(())
    })
    .await?
}

#[tokio::test]
async fn rejects_invalid_lane_and_open_before_reaching_relay() -> Result<()> {
    let (client, addr, listener, _dir) = setup().await?;
    timeout(START, async {
        assert!(client.connect(addr, "wrong.invalid")?.await.is_err());
        for (label, bytes) in [
            (0, vec![]),
            (1, vec![0, 255, 255, 255, 255]),
            (1, vec![1, 0, 0, 0, 1, 1]),
        ] {
            let c = client.connect(addr, "localhost")?.await?;
            let mut a = c.open_bi().await?;
            let mut b = c.open_bi().await?;
            a.0.write_all(&[0]).await?;
            b.0.write_all(&[label]).await?;
            a.0.write_all(&bytes).await?;
            c.closed().await;
        }
        assert!(
            timeout(Duration::from_millis(25), listener.accept())
                .await
                .is_err()
        );
        Result::Ok(())
    })
    .await?
}

#[tokio::test]
async fn graceful_local_close_drains_both_lanes() -> Result<()> {
    let (client, addr, listener, _dir) = setup().await?;
    timeout(START, async {
        let c = client.connect(addr, "localhost")?.await?;
        let (mut a, mut b, mut ws) = admit_test(&c, &listener, true).await?;
        ws.send(Message::binary(vec![1, 2])).await?;
        ws.send(Message::binary(vec![0, 3])).await?;
        ws.close(None).await?;
        // Transport ACK need not imply application delivery.
        tokio::time::sleep(Duration::from_millis(60)).await;
        assert!(c.close_reason().is_none());
        assert_eq!(
            read(&mut a.1, 0, FRAME).await?,
            Some(Message::binary(vec![0, 3]))
        );
        assert_eq!(
            read(&mut b.1, 1, FRAME).await?,
            Some(Message::binary(vec![1, 2]))
        );
        Result::Ok(())
    })
    .await?
}

#[cfg(feature = "bench-loopback")]
#[tokio::test]
async fn same_session_across_address_and_port_change() -> Result<()> {
    use std::{
        net::Ipv6Addr,
        sync::atomic::{AtomicBool, Ordering},
    };
    use tokio::net::UdpSocket;

    let (client, addr, listener, _dir) = setup().await?;
    let front = UdpSocket::bind(LOCAL).await?;
    let entry = front.local_addr()?;
    let phone = client.local_addr()?;
    let v4 = UdpSocket::bind(LOCAL).await?;
    let v6 = UdpSocket::bind((Ipv6Addr::LOCALHOST, 0)).await?;
    let moved = Arc::new(AtomicBool::new(false));
    let path = moved.clone();
    let forwarder = tokio::spawn(async move {
        let mut buf = [0; 65536];
        let mut v4buf = [0; 65536];
        let mut v6buf = [0; 65536];
        loop {
            tokio::select! {
                Ok((n, from)) = front.recv_from(&mut buf) => {
                    assert_eq!(from, phone);
                    if path.load(Ordering::SeqCst) {
                        v6.send_to(&buf[..n], (Ipv6Addr::LOCALHOST, addr.port())).await.unwrap();
                    } else {
                        v4.send_to(&buf[..n], addr).await.unwrap();
                    }
                }
                Ok(n) = v4.recv(&mut v4buf) => {
                    if !path.load(Ordering::SeqCst) {
                        front.send_to(&v4buf[..n], phone).await.unwrap();
                    }
                }
                Ok(n) = v6.recv(&mut v6buf) => {
                    front.send_to(&v6buf[..n], phone).await.unwrap();
                }
            }
        }
    });
    timeout(START, async {
        let c = client.connect(entry, "localhost")?.await?;
        let (mut a, _b, mut ws) = admit_test(&c, &listener, true).await?;
        moved.store(true, Ordering::SeqCst);
        for i in 0..5 {
            let key = Message::binary(vec![0, i]);
            write(&mut a.0, key.clone()).await?;
            assert_eq!(ws.next().await.unwrap()?, key);
            ws.send(key.clone()).await?;
            assert_eq!(read(&mut a.1, 0, FRAME).await?, Some(key));
        }
        Result::Ok(())
    })
    .await??;
    forwarder.abort();
    Ok(())
}
