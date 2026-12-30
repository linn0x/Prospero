package main

import (
	"flag"
	"fmt"
	"math/rand"
	"net"
	"net/netip"
	"sync"
	"sync/atomic"
	"time"

	"golang.zx2c4.com/wireguard/conn"
)

var delay = flag.Float64("delay", 0, "milliseconds per hub leg")
var jitter = flag.Float64("jitter", 0, "uniform jitter in milliseconds")
var loss = flag.Float64("loss", 0, "drop probability per outer datagram")
var mbps = flag.Float64("mbps", 0, "limit each direction, zero for unlimited")
var seed = flag.Int64("seed", 42, "link random seed")

type counters struct {
	Packets int64 `json:"packets"`
	Bytes   int64 `json:"bytes"`
	Dropped int64 `json:"dropped"`
	Phone   int64 `json:"phoneBytes"`
	Mac     int64 `json:"macBytes"`
}
type packet struct {
	socket     *net.UDPConn
	dest       netip.AddrPort
	data       []byte
	due        time.Time
	generation uint64
}
type link struct {
	phone       bool
	available   time.Time
	queue       chan packet
	generation  uint64         // changes on the phone's return link at each NAT switch
	destination netip.AddrPort // WireGuard hub's currently reachable phone address
}
type fabric struct {
	mu      sync.Mutex
	count   counters
	blocked bool
	random  *rand.Rand
	links   map[[2]netip.AddrPort]*link
}

func newFabric() *fabric {
	return &fabric{random: rand.New(rand.NewSource(*seed)), links: make(map[[2]netip.AddrPort]*link)}
}
func (f *fabric) stats() counters { f.mu.Lock(); defer f.mu.Unlock(); return f.count }
func (f *fabric) connect(phone, hub, mac netip.AddrPort) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, ports := range [][2]netip.AddrPort{{phone, hub}, {hub, phone}, {mac, hub}, {hub, mac}} {
		if f.links[ports] != nil {
			continue
		}
		f.links[ports] = f.newLink(ports[0] == phone || ports[1] == phone)
	}
}

// A port or family change keeps the same physical link queues. The
// retired path no longer accepts replies, including ones still in flight.
func (f *fabric) addPaths(phone, hub *localBind) {
	f.mu.Lock()
	defer f.mu.Unlock()
	client, server := phone.sockets.Load(), hub.sockets.Load()
	p, h := address(client[0]), address(server[0])
	phone.down = f.links[[2]netip.AddrPort{h, p}]
	phone.down.destination = p
	for index, s := range client {
		if index == 0 {
			continue
		}
		a, b := address(s), address(server[index/2])
		f.links[[2]netip.AddrPort{a, b}] = f.links[[2]netip.AddrPort{p, h}]
		f.links[[2]netip.AddrPort{b, a}] = f.links[[2]netip.AddrPort{h, p}]
	}
}

func (f *fabric) block(on bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.blocked = on
}

func (f *fabric) newLink(phone bool) *link {
	l := &link{phone: phone}
	if *delay > 0 || *jitter > 0 || *mbps > 0 {
		l.queue = make(chan packet, 4096)
		go func() {
			for p := range l.queue {
				time.Sleep(time.Until(p.due))
				f.mu.Lock()
				f.deliver(l, p)
				f.mu.Unlock()
			}
		}()
	}
	return l
}

// Check at delivery under f.mu so a switch also cuts off queued replies.
func (f *fabric) deliver(l *link, p packet) error {
	if l.generation != p.generation || (l.destination.IsValid() && l.destination != p.dest) {
		f.count.Dropped++
		return nil
	}
	_, err := p.socket.WriteToUDPAddrPort(p.data, p.dest)
	if err != nil {
		f.count.Dropped++
	}
	return err
}

// Count outer UDP payloads, including attempted sends dropped by the shaper.
// Each leg serializes independently, preserving packet order within a direction.
func (f *fabric) send(s *net.UDPConn, to netip.AddrPort, b []byte) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	l := f.links[[2]netip.AddrPort{address(s), to}]
	if l == nil {
		return fmt.Errorf("unexpected UDP route")
	}
	return f.forward(l, s, to, b, l.generation)
}

// Caller holds f.mu across the PRNG sample, packet counters and queue.
func (f *fabric) forward(l *link, s *net.UDPConn, to netip.AddrPort, b []byte, generation uint64) error {
	n := int64(len(b))
	f.count.Packets++
	f.count.Bytes += n
	if l.phone {
		f.count.Phone += n
	} else {
		f.count.Mac += n
	}
	if (f.blocked && l.phone) || f.random.Float64() < *loss {
		f.count.Dropped++
		return nil
	}
	p := packet{socket: s, dest: to, data: b, generation: generation}
	if l.queue == nil {
		return f.deliver(l, p)
	}
	now := time.Now()
	if l.available.Before(now) {
		l.available = now
	}
	if *mbps > 0 {
		l.available = l.available.Add(time.Duration(float64(n) * 8000 / *mbps))
	}
	lag := max(0, *delay+*jitter*(2*f.random.Float64()-1))
	p.due = l.available.Add(time.Duration(lag * float64(time.Millisecond)))
	p.data = append([]byte(nil), b...)
	select {
	case l.queue <- p:
	default:
		f.count.Dropped++
	}
	return nil
}

func listen(port uint16) (*net.UDPConn, error) {
	return net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: int(port)})
}
func listen6(port uint16) (*net.UDPConn, error) {
	return net.ListenUDP("udp6", &net.UDPAddr{IP: net.IPv6loopback, Port: int(port)})
}

// IPv4 and IPv6 port numbers can overlap. An address change must also
// change the observed port so that both tests exercise a new tuple.
func distinctSocket(v6 bool, used map[uint16]bool) (*net.UDPConn, error) {
	bind := listen
	if v6 {
		bind = listen6
	}
	for i := 0; i < 16; i++ {
		s, err := bind(0)
		if err != nil {
			return nil, err
		}
		port := address(s).Port()
		if !used[port] {
			used[port] = true
			return s, nil
		}
		s.Close()
	}
	return nil, fmt.Errorf("could not bind distinct loopback ports")
}

func address(s *net.UDPConn) netip.AddrPort { return s.LocalAddr().(*net.UDPAddr).AddrPort() }

// All physical sockets must be loopback. Bind the extra paths before
// starting so switching a phone's outbound path doesn't restart the tunnel.
type sockets [4]*net.UDPConn

type localBind struct {
	f          *fabric
	down       *link
	phone, hub bool
	sockets    atomic.Pointer[sockets]
	active     atomic.Uint32
}

func (*localBind) BatchSize() int       { return 1 }
func (*localBind) SetMark(uint32) error { return nil }
func (*localBind) ParseEndpoint(s string) (conn.Endpoint, error) {
	addr, err := netip.ParseAddrPort(s)
	if err != nil || !addr.Addr().IsLoopback() {
		return nil, fmt.Errorf("invalid test endpoint")
	}
	return &conn.StdNetEndpoint{AddrPort: addr}, nil
}
func (b *localBind) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
	var list sockets
	var readers []conn.ReceiveFunc
	// Phone paths are two ports per family. The hub listens on both
	// families at one fixed port and the Mac needs only IPv4.
	count := 1
	if b.phone {
		count = 4
	} else if b.hub {
		count = 2
	}
	used := make(map[uint16]bool)
	for i := 0; i < count; i++ {
		var socket *net.UDPConn
		var err error
		switch {
		case i == 0:
			socket, err = listen(port)
		case b.hub:
			socket, err = listen6(address(list[0]).Port())
		default:
			socket, err = distinctSocket(i >= 2, used)
		}
		if err != nil {
			list.close()
			return nil, 0, err
		}
		if i == 0 {
			used[address(socket).Port()] = true
		}
		list[i] = socket
		readers = append(readers, func(p [][]byte, sizes []int, eps []conn.Endpoint) (int, error) {
			n, addr, err := socket.ReadFromUDPAddrPort(p[0])
			if b.sockets.Load() != &list {
				return 0, net.ErrClosed
			}
			if err != nil {
				return 0, err
			}
			sizes[0] = n
			eps[0] = &conn.StdNetEndpoint{AddrPort: addr}
			return 1, nil
		})
	}
	if !b.sockets.CompareAndSwap(nil, &list) {
		list.close()
		return nil, 0, conn.ErrBindAlreadyOpen
	}
	return readers, address(list[0]).Port(), nil
}

func (list *sockets) close() {
	if list != nil {
		for _, s := range list {
			if s != nil {
				s.Close()
			}
		}
	}
}

func (b *localBind) Close() error {
	b.sockets.Swap(nil).close()
	return nil
}

func (b *localBind) Send(p [][]byte, e conn.Endpoint) error {
	list := b.sockets.Load()
	if list == nil {
		return net.ErrClosed
	}
	index := b.active.Load()
	to := e.(*conn.StdNetEndpoint).AddrPort
	if b.phone {
		// Both loopback addresses serve the same hub port. Until it has
		// seen the new authenticated packet, send to its matching family.
		host := netip.AddrFrom4([4]byte{127, 0, 0, 1})
		if index >= 2 {
			host = netip.IPv6Loopback()
		}
		to = netip.AddrPortFrom(host, to.Port())
	} else if b.hub && to.Addr().Is6() {
		index = 1
	}
	for _, buf := range p {
		if err := b.f.send(list[index], to, buf); err != nil {
			return err
		}
	}
	return nil
}
