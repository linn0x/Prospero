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
	socket *net.UDPConn
	dest   netip.AddrPort
	data   []byte
	due    time.Time
}
type link struct {
	phone     bool
	available time.Time
	queue     chan packet
}
type fabric struct {
	mu     sync.Mutex
	count  counters
	random *rand.Rand
	links  map[[2]netip.AddrPort]*link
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
		l := &link{phone: ports[0] == phone || ports[1] == phone}
		if *delay > 0 || *jitter > 0 || *mbps > 0 {
			l.queue = make(chan packet, 4096)
			go func() {
				for p := range l.queue {
					if !p.dest.IsValid() {
						p.socket.Close()
						return
					}
					time.Sleep(time.Until(p.due))
					p.socket.WriteToUDPAddrPort(p.data, p.dest)
				}
			}()
		}
		f.links[ports] = l
	}
}

// The sender has already handed off any queued packets. On a port change,
// stop reads now but let those packets finish crossing the simulated link.
func (f *fabric) retire(s *net.UDPConn) error {
	addr := address(s)
	f.mu.Lock()
	var outgoing chan packet
	for ends, l := range f.links {
		if ends[0] == addr {
			outgoing = l.queue
			delete(f.links, ends)
		} else if ends[1] == addr {
			if l.queue != nil {
				close(l.queue)
			}
			delete(f.links, ends)
		}
	}
	f.mu.Unlock()
	if outgoing == nil {
		return s.Close()
	}
	s.SetReadDeadline(time.Now())
	outgoing <- packet{socket: s}
	return nil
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
	n := int64(len(b))
	f.count.Packets++
	f.count.Bytes += n
	if l.phone {
		f.count.Phone += n
	} else {
		f.count.Mac += n
	}
	if f.random.Float64() < *loss {
		f.count.Dropped++
		return nil
	}
	if l.queue == nil {
		_, err := s.WriteToUDPAddrPort(b, to)
		return err
	}
	now := time.Now()
	if l.available.Before(now) {
		l.available = now
	}
	if *mbps > 0 {
		l.available = l.available.Add(time.Duration(float64(n) * 8000 / *mbps))
	}
	lag := max(0, *delay+*jitter*(2*f.random.Float64()-1))
	due := l.available.Add(time.Duration(lag * float64(time.Millisecond)))
	select {
	case l.queue <- packet{s, to, append([]byte(nil), b...), due}:
	default:
		f.count.Dropped++
	}
	return nil
}

func listen(port uint16) (*net.UDPConn, error) {
	return net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: int(port)})
}
func address(s *net.UDPConn) netip.AddrPort { return s.LocalAddr().(*net.UDPAddr).AddrPort() }

// The stock WireGuard bind listens on wildcard addresses. Restrict every
// socket to loopback, and send only along the four predeclared links.
type localBind struct {
	f      *fabric
	socket atomic.Pointer[net.UDPConn]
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
	s, err := listen(port)
	if err != nil {
		return nil, 0, err
	}
	if !b.socket.CompareAndSwap(nil, s) {
		s.Close()
		return nil, 0, conn.ErrBindAlreadyOpen
	}
	recv := func(p [][]byte, sizes []int, eps []conn.Endpoint) (int, error) {
		n, addr, err := s.ReadFromUDPAddrPort(p[0])
		if b.socket.Load() != s {
			return 0, net.ErrClosed
		}
		if err != nil {
			return 0, err
		}
		sizes[0] = n
		eps[0] = &conn.StdNetEndpoint{AddrPort: addr}
		return 1, nil
	}
	return []conn.ReceiveFunc{recv}, address(s).Port(), nil
}
func (b *localBind) Close() error {
	if s := b.socket.Swap(nil); s != nil {
		return b.f.retire(s)
	}
	return nil
}
func (b *localBind) Send(p [][]byte, e conn.Endpoint) error {
	s := b.socket.Load()
	if s == nil {
		return net.ErrClosed
	}
	for _, buf := range p {
		if err := b.f.send(s, e.(*conn.StdNetEndpoint).AddrPort, buf); err != nil {
			return err
		}
	}
	return nil
}
