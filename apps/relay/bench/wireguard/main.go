// Three userspace WireGuard devices. All physical sockets are loopback.
// The hub forwards inner IP packets to the opposite peer via AllowedIPs.
package main

import (
	"bufio"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"os"
	"time"

	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

const mtu = 1420

var phoneIP = netip.MustParseAddr("10.137.0.1")
var macIP = netip.MustParseAddr("10.137.0.2")

// No host IP forwarding or TUN device is involved. This queue joins the
// WireGuard hub's authenticated receive and transmit paths.
type route struct {
	packets chan []byte
	done    chan struct{}
	events  chan tun.Event
}

func (*route) File() *os.File             { return nil }
func (*route) Name() (string, error)      { return "wgbench", nil }
func (*route) MTU() (int, error)          { return mtu, nil }
func (*route) BatchSize() int             { return 1 }
func (r *route) Events() <-chan tun.Event { return r.events }
func (r *route) Close() error             { close(r.done); close(r.events); return nil }
func (r *route) Read(p [][]byte, sizes []int, off int) (int, error) {
	select {
	case <-r.done:
		return 0, os.ErrClosed
	case b := <-r.packets:
		sizes[0] = copy(p[0][off:], b)
		return 1, nil
	}
}
func (r *route) Write(p [][]byte, off int) (int, error) {
	for i, pkt := range p {
		select {
		case <-r.done:
			return i, os.ErrClosed
		case r.packets <- append([]byte(nil), pkt[off:]...):
		}
	}
	return len(p), nil
}

func must[T any](v T, err error) T {
	if err != nil {
		log.Fatal(err)
	}
	return v
}

type peer struct {
	wg      *device.Device
	network *netstack.Net
	addr    netip.AddrPort
	pub     []byte
	bind    *localBind
}

func (p peer) add(remote peer, allowed netip.Addr) {
	p.configure(fmt.Sprintf("public_key=%x\nallowed_ip=%s/32\nendpoint=%s\n", remote.pub, allowed, remote.addr))
}
func (p peer) configure(config string) {
	if p.wg.IpcSet(config) != nil {
		log.Fatal("could not configure test peer")
	}
}

// The lower bit selects a port, the upper bit selects the IP family.
func (p peer) roam(changeFamily bool) {
	f := p.bind.f
	f.mu.Lock()
	defer f.mu.Unlock()
	old := p.bind.active.Load()
	next := old ^ 1
	if changeFamily {
		next = old ^ 2
	}
	p.bind.active.Store(next)
	p.bind.down.generation++
	p.bind.down.destination = address(p.bind.sockets.Load()[next])
}

func newPeer(f *fabric, ip netip.Addr, key *ecdh.PrivateKey, port uint16) peer {
	var nic tun.Device
	var p peer
	if ip.IsValid() {
		var err error
		nic, p.network, err = netstack.CreateNetTUN([]netip.Addr{ip}, nil, mtu)
		if err != nil {
			log.Fatal(err)
		}
	} else {
		nic = &route{make(chan []byte, 1024), make(chan struct{}), make(chan tun.Event)}
	}
	bind := &localBind{f: f, phone: ip == phoneIP, hub: !ip.IsValid()}
	p.bind = bind
	p.wg = device.NewDevice(nic, bind, device.NewLogger(device.LogLevelSilent, ""))
	if key == nil {
		key = must(ecdh.X25519().GenerateKey(rand.Reader))
	}
	p.pub = key.PublicKey().Bytes()
	p.configure(fmt.Sprintf("private_key=%x\nlisten_port=%d\n", key.Bytes(), port))
	if err := p.wg.Up(); err != nil {
		log.Fatal(err)
	}
	p.addr = address(bind.sockets.Load()[0])
	return p
}

// Drop all hub sessions and routing state. Only its generated identity and
// static configuration survive. Neither endpoint is signalled or rekeyed.
func restartHub(hub, phone, mac peer, key *ecdh.PrivateKey) peer {
	hub.wg.Close()
	next := newPeer(hub.bind.f, netip.Addr{}, key, hub.addr.Port())
	if next.addr != hub.addr {
		log.Fatal("could not reuse hub address")
	}
	next.add(phone, phoneIP)
	next.add(mac, macIP)
	return next
}

func bridge(listener net.Listener, dial func() (net.Conn, error)) {
	for {
		local, err := listener.Accept()
		if err != nil {
			return
		}
		go func() {
			defer local.Close()
			remote, err := dial()
			if err != nil {
				return
			}
			defer remote.Close()
			done := make(chan struct{}, 2)
			copyTo := func(w, r net.Conn) { io.Copy(w, r); done <- struct{}{} }
			go copyTo(local, remote)
			go copyTo(remote, local)
			<-done
		}()
	}
}

func main() {
	target := flag.Int("target", 0, "loopback daemon TCP port")
	samples := flag.Int("samples", 100, "standalone raw UDP and tunnel echoes when target is zero")
	quic := flag.Int("quic", 0, "loopback relay QUIC sidecar UDP port")
	front := flag.Int("front", 0, "loopback UDP port for the daemon")
	clientPort := flag.Int("phone", 0, "loopback UDP port for the client")
	flag.Parse()
	if *target < 0 || *target > 65535 || *samples < 1 || *delay < 0 || *jitter < 0 || *mbps < 0 || *loss < 0 || *loss > 1 {
		log.Fatal("invalid arguments")
	}
	f := newFabric()
	if *quic != 0 || *front != 0 || *clientPort != 0 {
		if *target != 0 {
			log.Fatal("choose either -target or -quic")
		}
		shapeQUIC(f, *quic, *front, *clientPort)
		return
	}
	hubKey := must(ecdh.X25519().GenerateKey(rand.Reader))
	hub := newPeer(f, netip.Addr{}, hubKey, 0)
	phone, mac := newPeer(f, phoneIP, nil, 0), newPeer(f, macIP, nil, 0)
	f.connect(phone.addr, hub.addr, mac.addr)
	f.addPaths(phone.bind, hub.bind)
	hub.add(phone, phoneIP)
	hub.add(mac, macIP)
	phone.add(hub, macIP)
	mac.add(hub, phoneIP)
	if *target == 0 {
		measure(f, phone, mac, *samples)
		return
	}
	inner := netip.AddrPortFrom(macIP, uint16(*target))
	daemon := fmt.Sprintf("127.0.0.1:%d", *target)
	server := must(mac.network.ListenTCPAddrPort(inner))
	go bridge(server, func() (net.Conn, error) { return net.DialTimeout("tcp4", daemon, 5*time.Second) })
	client := must(net.Listen("tcp4", "127.0.0.1:0"))
	go bridge(client, func() (net.Conn, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		return phone.network.DialContextTCPAddrPort(ctx, inner)
	})
	out := json.NewEncoder(os.Stdout)
	out.Encode(map[string]int{"port": client.Addr().(*net.TCPAddr).Port})
	in := bufio.NewScanner(os.Stdin)
	for in.Scan() {
		switch in.Text() {
		case "stats":
			out.Encode(f.stats())
		case "restart":
			hub = restartHub(hub, phone, mac, hubKey)
			out.Encode(map[string]bool{"ok": true})
		case "roam":
			phone.roam(false)
			out.Encode(map[string]bool{"roamed": true})
		case "address":
			phone.roam(true)
			out.Encode(map[string]bool{"ok": true})
		case "block", "unblock":
			f.block(in.Text() == "block")
			out.Encode(map[string]bool{"ok": true})
		default:
			log.Fatal("expected stats, restart, roam, address, block or unblock")
		}
	}
}
