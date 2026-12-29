//! Lab-only adapter: exercise a source IP change without a wildcard bind
//! or adding a second loopback address. Both sockets feed one Quinn endpoint.
use quinn::{
    AsyncUdpSocket, Endpoint, Runtime, ServerConfig, TokioRuntime, UdpPoller,
    udp::{RecvMeta, Transmit},
};
use std::{
    io::{self, IoSliceMut},
    net::{Ipv4Addr, Ipv6Addr, SocketAddr, UdpSocket},
    pin::Pin,
    sync::Arc,
    task::{Context, Poll, ready},
};

type Socket = Arc<dyn AsyncUdpSocket>;
type Poller = Pin<Box<dyn UdpPoller>>;
#[derive(Debug)]
struct Dual(Socket, Socket);
#[derive(Debug)]
struct Writable(Poller, Poller);

impl UdpPoller for Writable {
    fn poll_writable(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        ready!(self.0.as_mut().poll_writable(cx))?;
        self.1.as_mut().poll_writable(cx)
    }
}

impl AsyncUdpSocket for Dual {
    fn create_io_poller(self: Arc<Self>) -> Poller {
        Box::pin(Writable(
            self.0.clone().create_io_poller(),
            self.1.clone().create_io_poller(),
        ))
    }

    fn try_send(&self, tx: &Transmit<'_>) -> io::Result<()> {
        let socket = if tx.destination.is_ipv4() {
            &self.0
        } else {
            &self.1
        };
        // A migrated path can have a different family than the first
        // packet's destination. The selected socket fixes the source IP.
        socket.try_send(&Transmit {
            src_ip: None,
            ..tx.clone()
        })
    }

    fn poll_recv(
        &self,
        cx: &mut Context<'_>,
        buffers: &mut [IoSliceMut<'_>],
        meta: &mut [RecvMeta],
    ) -> Poll<io::Result<usize>> {
        match self.0.poll_recv(cx, buffers, meta) {
            Poll::Pending => self.1.poll_recv(cx, buffers, meta),
            status => status,
        }
    }

    fn local_addr(&self) -> io::Result<SocketAddr> {
        self.0.local_addr()
    }
}

pub(super) fn bind(config: ServerConfig, bind: SocketAddr) -> io::Result<Endpoint> {
    if bind.ip() != Ipv4Addr::LOCALHOST {
        return Err(io::Error::other("dual loopback requires 127.0.0.1"));
    }
    let rt = Arc::new(TokioRuntime);
    let v4 = rt.wrap_udp_socket(UdpSocket::bind(bind)?)?;
    let v6 = rt.wrap_udp_socket(UdpSocket::bind((
        Ipv6Addr::LOCALHOST,
        v4.local_addr()?.port(),
    ))?)?;
    Endpoint::new_with_abstract_socket(Default::default(), Some(config), Arc::new(Dual(v4, v6)), rt)
}
