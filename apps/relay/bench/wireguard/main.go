// Three userspace WireGuard devices. All physical sockets are IPv4 loopback.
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

// Retain the peer configuration and cryptographic state while the outer
// source port changes. The original hub learns it from authenticated traffic.
func (p *peer) roam(f *fabric, hub, mac peer) {
	old := p.addr
	for i := 0; i < 3 && p.addr == old; i++ {
		p.configure("listen_port=0\n")
		p.addr = address(p.bind.socket.Load())
	}
	if old == p.addr {
		log.Fatal("source port unchanged")
	}
	f.connect(p.addr, hub.addr, mac.addr)
}

func newPeer(f *fabric, ip netip.Addr) peer {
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
	bind := &localBind{f: f}
	p.bind = bind
	p.wg = device.NewDevice(nic, bind, device.NewLogger(device.LogLevelSilent, ""))
	key := must(ecdh.X25519().GenerateKey(rand.Reader))
	p.pub = key.PublicKey().Bytes()
	p.configure(fmt.Sprintf("private_key=%x\n", key.Bytes()))
	if err := p.wg.Up(); err != nil {
		log.Fatal(err)
	}
	p.addr = address(bind.socket.Load())
	return p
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
	flag.Parse()
	if *target < 0 || *target > 65535 || *samples < 1 || *delay < 0 || *jitter < 0 || *mbps < 0 || *loss < 0 || *loss > 1 {
		log.Fatal("invalid arguments")
	}
	f := newFabric()
	hub, phone, mac := newPeer(f, netip.Addr{}), newPeer(f, phoneIP), newPeer(f, macIP)
	f.connect(phone.addr, hub.addr, mac.addr)
	hub.add(phone, phoneIP)
	hub.add(mac, macIP)
	phone.add(hub, macIP)
	mac.add(hub, phoneIP)
	if *target == 0 {
		measure(f, phone, hub, mac, *samples)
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
		case "roam":
			phone.roam(f, hub, mac)
			out.Encode(map[string]bool{"roamed": true})
		default:
			log.Fatal("expected stats or roam")
		}
	}
}
