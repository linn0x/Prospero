// A hub that only forwards UDP, with a second outbound port to model roaming.
// Compare one ordered pipe with separate priority streams on identical QUIC stacks.
use quinn::{ClientConfig, Connection, Endpoint, RecvStream, ServerConfig};
use rustls::pki_types::{CertificateDer, PrivatePkcs8KeyDer};
use serde_json::{Value, json};
use std::{
    collections::VecDeque,
    net::{Ipv4Addr, SocketAddr},
    sync::{Arc, Mutex},
};
use tokio::{
    net::UdpSocket,
    time::{Duration, Instant, sleep_until, timeout},
};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
const LOCAL: (Ipv4Addr, u16) = (Ipv4Addr::LOCALHOST, 0);
const KEY: usize = 64;
const BULK: usize = 1024;
const KEY_MS: u64 = 30;
const BULK_MS: u64 = 6;

#[derive(Default)]
struct Counts {
    loss: &'static str,
    seed: u64,
    bytes: u64,
    packets: u64,
    dropped: u64,
}

impl Counts {
    fn drop_packet(&mut self, down: bool, n: usize) -> bool {
        self.bytes += n as u64;
        self.packets += 1;
        let every = match self.loss {
            "bulk" if down && n >= BULK => 32,
            "mixed" => 64,
            // QUIC path MTU probes are at least 1200 bytes. A single 1024-byte
            // app record plus headers and ACK fits below that threshold.
            "one" if down && (BULK..1200).contains(&n) && self.dropped == 0 => 1,
            _ => return false,
        };
        // A deterministic packet sampler. It never generates protocol material.
        self.seed ^= self.seed << 13;
        self.seed ^= self.seed >> 7;
        self.seed ^= self.seed << 17;
        if !self.seed.is_multiple_of(every) {
            return false;
        }
        self.dropped += 1;
        true
    }
}

struct Hub {
    address: SocketAddr,
    migrated: SocketAddr,
    counts: Arc<Mutex<Counts>>,
    worker: tokio::task::JoinHandle<()>,
}

impl Drop for Hub {
    fn drop(&mut self) {
        self.worker.abort();
    }
}

impl Hub {
    async fn new(
        client: SocketAddr,
        rebound: SocketAddr,
        server: SocketAddr,
        delay: Duration,
    ) -> Result<Self> {
        let front = UdpSocket::bind(LOCAL).await?;
        let first = UdpSocket::bind(LOCAL).await?;
        let second = UdpSocket::bind(LOCAL).await?;
        let address = front.local_addr()?;
        let migrated = second.local_addr()?;
        let counts = Arc::new(Mutex::new(Counts::default()));
        let stats = counts.clone();
        let worker = tokio::spawn(async move {
            let (mut a, mut b, mut c) = ([0u8; 65536], [0u8; 65536], [0u8; 65536]);
            let mut queue = VecDeque::<(Instant, &UdpSocket, SocketAddr, Vec<u8>)>::new();
            loop {
                let deadline = queue.front().map_or_else(Instant::now, |q| q.0);
                let (from, data, socket, target, down) = tokio::select! {
                    biased;
                    _ = sleep_until(deadline), if !queue.is_empty() => {
                        let (_, socket, target, data) = queue.pop_front().unwrap();
                        socket.send_to(&data, target).await.unwrap();
                        continue;
                    }
                    Ok((n, from)) = front.recv_from(&mut a) =>
                        (from, &a[..n], if from == client { &first } else { &second }, server, false),
                    Ok((n, from)) = first.recv_from(&mut b) => (from, &b[..n], &front, client, true),
                    Ok((n, from)) = second.recv_from(&mut c) => (from, &c[..n], &front, rebound, true),
                };
                if (down && from != server) || (!down && from != client && from != rebound) {
                    continue;
                }
                if stats.lock().unwrap().drop_packet(down, data.len()) {
                    continue;
                }
                queue.push_back((Instant::now() + delay, socket, target, data.to_vec()));
            }
        });
        Ok(Self {
            address,
            migrated,
            counts,
            worker,
        })
    }
}

fn ms(t: Instant) -> f64 {
    t.elapsed().as_secs_f64() * 1000.
}
fn percentiles(mut times: Vec<f64>) -> Value {
    times.sort_by(f64::total_cmp);
    let at = |p: usize| times[(times.len() * p).div_ceil(100) - 1];
    json!({"n":times.len(), "p50":at(50usize), "p95":at(95usize), "p99":at(99usize)})
}

// Raw UDP sends only fixed dummy bytes and measures the timer and socket floor.
async fn floor(delay: Duration) -> Result<Value> {
    let server = UdpSocket::bind(LOCAL).await?;
    let client = UdpSocket::bind(LOCAL).await?;
    let hub = Hub::new(
        client.local_addr()?,
        client.local_addr()?,
        server.local_addr()?,
        delay,
    )
    .await?;
    let mut times = vec![];
    for i in 0..30 {
        let t = Instant::now();
        let mut bytes = [0u8; KEY];
        client.send_to(&[i; KEY], hub.address).await?;
        let (n, from) = server.recv_from(&mut bytes).await?;
        server.send_to(&bytes[..n], from).await?;
        let (n, _) = client.recv_from(&mut bytes).await?;
        assert_eq!(&bytes[..n], &[i; KEY]);
        times.push(ms(t));
    }
    Ok(percentiles(times))
}

// 0-RTT can be replayed. Only this constant, side-effect-free test probe
// is sent early. No session data, authentication or keys are sent in it.
async fn probe(client: &Connection, t: Instant) -> Result<f64> {
    let (mut tx, mut rx) = client.open_bi().await?;
    tx.write_all(b"?").await?;
    tx.finish()?;
    assert_eq!(rx.read_to_end(1).await?, b"?");
    Ok(ms(t))
}

async fn answer(server: &Connection) -> Result<()> {
    let (mut tx, mut rx) = server.accept_bi().await?;
    assert_eq!(rx.read_to_end(1).await?, b"?");
    tx.write_all(b"?").await?;
    tx.finish()?;
    Ok(())
}

async fn setup(
    cert: CertificateDer<'static>,
    key: &[u8],
    delay: Duration,
) -> Result<(Endpoint, Endpoint, Connection, Connection, Hub, Value)> {
    let server_cfg = ServerConfig::with_single_cert(
        vec![cert.clone()],
        PrivatePkcs8KeyDer::from(key.to_vec()).into(),
    )?;
    let server = Endpoint::server(server_cfg, LOCAL.into())?;
    let mut roots = rustls::RootCertStore::empty();
    roots.add(cert)?;
    let mut client = Endpoint::client(LOCAL.into())?;
    client.set_default_client_config(ClientConfig::with_root_certificates(Arc::new(roots))?);
    let fresh = std::net::UdpSocket::bind(LOCAL)?;
    fresh.set_nonblocking(true)?;
    let hub = Hub::new(
        client.local_addr()?,
        fresh.local_addr()?,
        server.local_addr()?,
        delay,
    )
    .await?;
    let t = Instant::now();
    let (c, s) = tokio::try_join!(
        async { Result::Ok(client.connect(hub.address, "localhost")?.await?) },
        async {
            Result::Ok(
                server
                    .accept()
                    .await
                    .unwrap()
                    .accept()?
                    .into_0rtt()
                    .unwrap()
                    .0,
            )
        }
    )?;
    let connect_ms = ms(t);
    let (first_ms, ()) = tokio::try_join!(probe(&c, t), answer(&s))?;
    c.close(0u32.into(), b"drop");
    let t = Instant::now();
    let (c, accepted) = client
        .connect(hub.address, "localhost")?
        .into_0rtt()
        .map_err(|_| "no TLS ticket")?;
    let (resume_ms, s) = tokio::try_join!(probe(&c, t), async {
        let (s, established) = server
            .accept()
            .await
            .unwrap()
            .accept()?
            .into_0rtt()
            .unwrap();
        answer(&s).await?;
        established.await;
        Result::Ok(s)
    })?;
    assert!(accepted.await, "early probe was rejected");
    let t = Instant::now();
    client.rebind(fresh)?;
    let (roam_ms, ()) = tokio::try_join!(probe(&c, t), answer(&s))?;
    assert_eq!(s.remote_address(), hub.migrated);
    let setup = json!({"coldHandshakeMs":connect_ms,"coldProbeMs":first_ms,"resumeProbeMs":resume_ms,"roamProbeMs":roam_ms});
    Ok((client, server, c, s, hub, setup))
}

// Each record carries a tag and a sequence, so corruption, gaps, duplicate
// delivery and reordering within either logical channel fail the trial.
fn frame<const N: usize>(tag: u8, seq: usize) -> [u8; N] {
    let mut data = [tag; N];
    data[1..9].copy_from_slice(&(seq as u64).to_be_bytes());
    data
}

async fn receive(mut rx: RecvStream, keys: usize, bulk: usize, start: Instant) -> Result<Vec<f64>> {
    let mut times = vec![];
    let mut seen = 0;
    let mut data = [0; BULK];
    while times.len() < keys || seen < bulk {
        rx.read_exact(&mut data[..1]).await?;
        if data[0] == 0 {
            rx.read_exact(&mut data[1..]).await?;
            assert_eq!(data, frame::<BULK>(0, seen));
            seen += 1;
        } else {
            rx.read_exact(&mut data[1..KEY]).await?;
            let stamp = u64::from_be_bytes(data[9..17].try_into()?);
            data[9..17].fill(1);
            assert_eq!(&data[..KEY], &frame::<KEY>(1, times.len()));
            times.push(ms(start) - stamp as f64 / 1e6);
        }
    }
    assert_eq!(seen, bulk);
    Ok(times)
}

async fn trial(
    client: &Connection,
    server: &Connection,
    split: bool,
    keys: usize,
    bulk: usize,
    witness: Option<&Hub>,
) -> Result<(Vec<f64>, f64, bool)> {
    let (mut tx, rx) = client.open_bi().await?;
    tx.write_all(b"start").await?;
    let (echo, mut requests) = server.accept_bi().await?;
    let mut hello = [0; 5];
    requests.read_exact(&mut hello).await?;
    assert_eq!(&hello, b"start");
    echo.set_priority(10)?;
    let echo = Arc::new(tokio::sync::Mutex::new(echo));
    let stream = if split {
        Arc::new(tokio::sync::Mutex::new(server.open_uni().await?))
    } else {
        echo.clone()
    };
    let start = Instant::now();
    let ((), (), (), (times, key_done), bulk_done) = tokio::try_join!(
        async {
            if let Some(hub) = witness {
                // Send the key only after the proxy actually discarded the
                // large packet, so both records cannot be coalesced.
                while hub.counts.lock().unwrap().dropped == 0 {
                    tokio::time::sleep(Duration::from_millis(1)).await;
                }
            }
            for i in 0..keys {
                sleep_until(start + Duration::from_millis(i as u64 * KEY_MS)).await;
                let mut key = frame::<KEY>(1, i);
                key[9..17].copy_from_slice(&(start.elapsed().as_nanos() as u64).to_be_bytes());
                tx.write_all(&key).await?;
            }
            Result::Ok(())
        },
        async {
            let mut key = [0; KEY];
            for _ in 0..keys {
                requests.read_exact(&mut key).await?;
                echo.lock().await.write_all(&key).await?;
            }
            Result::Ok(())
        },
        async {
            for i in 0..bulk {
                sleep_until(start + Duration::from_millis(i as u64 * BULK_MS)).await;
                stream.lock().await.write_all(&frame::<BULK>(0, i)).await?;
            }
            Result::Ok(())
        },
        async {
            let times = receive(rx, keys, if split { 0 } else { bulk }, start).await?;
            Result::Ok((times, Instant::now()))
        },
        async {
            if split && bulk > 0 {
                receive(client.accept_uni().await?, 0, bulk, start).await?;
            }
            Result::Ok(Instant::now())
        }
    )?;
    Ok((times, ms(start), split && key_done < bulk_done))
}

// Alternate layouts on the *same* connection. Drop one large packet, then
// send a key and count whether its reply beats retransmission of the bulk.
async fn one_drop(c: &Connection, s: &Connection, hub: &Hub, seed: u64) -> Result<Value> {
    trial(c, s, false, 20, 0, None).await?;
    let mut samples = [Vec::new(), Vec::new()];
    let mut early = 0;
    for i in 0..32 {
        let split = (i % 2 == 0) == (seed % 2 == 1);
        *hub.counts.lock().unwrap() = Counts {
            loss: "one",
            seed,
            ..Counts::default()
        };
        let (echo, _, first) =
            timeout(Duration::from_secs(4), trial(c, s, split, 1, 1, Some(hub))).await??;
        assert_eq!(hub.counts.lock().unwrap().dropped, 1);
        samples[split as usize].push(echo[0]);
        early += usize::from(first);
    }
    let [ordered, split] = samples;
    Ok(
        json!({"orderedMs":percentiles(ordered),"splitMs":percentiles(split),"splitBeforeBulk":early}),
    )
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<()> {
    let args: Vec<_> = std::env::args().collect();
    let cert = CertificateDer::from(std::fs::read(&args[1])?);
    let key = std::fs::read(&args[2])?;
    let keys: usize = args[3].parse()?;
    let delay = Duration::from_millis(args[4].parse()?);
    let seed: u64 = args[5].parse()?;
    assert!((10..=5000).contains(&keys) && seed > 0 && delay.as_millis() <= 200);
    let bulk = keys * (KEY_MS / BULK_MS) as usize + 10;
    println!(
        "{}",
        json!({"rawUdpMs":timeout(Duration::from_secs(30),floor(delay)).await??, "oneWayMs":delay.as_millis()})
    );
    {
        let (_client, _server, c, s, hub, _) =
            timeout(Duration::from_secs(15), setup(cert.clone(), &key, delay)).await??;
        println!(
            "{}",
            json!({"seed":seed, "oneWayMs":delay.as_millis(), "oneDrop":one_drop(&c,&s,&hub,seed).await?})
        );
    }
    let split_first = seed % 2 == 1;
    for loss in ["clean", "bulk", "mixed"] {
        for split in [split_first, !split_first] {
            let (_client, _server, c, s, hub, setup) =
                timeout(Duration::from_secs(15), setup(cert.clone(), &key, delay)).await??;
            let (idle, _, _) = trial(&c, &s, false, 20, 0, None).await?;
            *hub.counts.lock().unwrap() = Counts {
                loss,
                seed,
                ..Counts::default()
            };
            let (echo, elapsed, _) = timeout(
                Duration::from_secs(30) + Duration::from_millis(keys as u64 * KEY_MS),
                trial(&c, &s, split, keys, bulk, None),
            )
            .await??;
            let counts = hub.counts.lock().unwrap();
            println!(
                "{}",
                json!({"seed":seed,"oneWayMs":delay.as_millis(),"loss":loss,"split":split,"setup":setup,
                "idleMs":percentiles(idle), "echoMs":percentiles(echo),"bulkBytes":bulk*BULK, "durationMs":elapsed, "udpBytes":counts.bytes,
                "udpPackets":counts.packets, "drops":counts.dropped, "serverLost":s.stats().path.lost_packets})
            );
        }
    }
    Ok(())
}
