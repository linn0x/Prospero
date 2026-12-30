// An outer UDP shaper for the shipping QUIC path. Forward opaque datagrams
// using exactly the same link queues, loss and serialization as WireGuard.
package main

import (
	"bufio"
	"encoding/json"
	"log"
	"net"
	"net/netip"
	"os"
)

type leg struct {
	f           *fabric
	ingress     *net.UDPConn
	up, down    *link
	destination netip.AddrPort
	routes      map[netip.AddrPort]*net.UDPConn
	used        map[uint16]bool
}

func (l *leg) forward(link *link, socket *net.UDPConn, to netip.AddrPort, data []byte, generation uint64) {
	if err := l.f.forward(link, socket, to, data, generation); err != nil {
		log.Fatal(err)
	}
}

func (l *leg) receive(peer, server netip.AddrPort, socket *net.UDPConn, generation uint64) {
	var data [65536]byte
	for {
		n, from, err := socket.ReadFromUDPAddrPort(data[:])
		if err != nil {
			log.Fatal(err)
		}
		if from != server {
			continue
		}
		l.f.mu.Lock()
		l.forward(l.down, l.ingress, peer, data[:n], generation)
		l.f.mu.Unlock()
	}
}

func (l *leg) run() {
	var data [65536]byte
	for {
		n, peer, err := l.ingress.ReadFromUDPAddrPort(data[:])
		if err != nil {
			log.Fatal(err)
		}
		if !peer.Addr().IsLoopback() {
			continue
		}
		l.f.mu.Lock()
		socket := l.routes[peer]
		if socket == nil {
			// The fixture runs for one trial. Bound the total open mappings,
			// including retired paths draining in-flight uplink datagrams.
			if len(l.used) >= 256 {
				log.Fatal("too many local QUIC paths")
			}
			socket = must(distinctSocket(l.destination.Addr().Is6(), l.used))
			l.routes[peer] = socket
			go l.receive(peer, l.destination, socket, l.down.generation)
		}
		l.forward(l.up, socket, l.destination, data[:n], l.up.generation)
		l.f.mu.Unlock()
	}
}

func (f *fabric) leg(port int, target int, phone bool) *leg {
	l := &leg{
		f: f, ingress: must(listen(uint16(port))), up: f.newLink(phone), down: f.newLink(phone),
		destination: netip.AddrPortFrom(netip.MustParseAddr("127.0.0.1"), uint16(target)),
		routes:      make(map[netip.AddrPort]*net.UDPConn),
		used:        map[uint16]bool{uint16(target): true},
	}
	go l.run()
	return l
}

func shapeQUIC(f *fabric, server, front, phone int) {
	if !validPort(server) || !validPort(front) || !validPort(phone) || front == phone || front == server || phone == server {
		log.Fatal("need three distinct loopback UDP ports")
	}
	f.leg(front, server, false)
	client := f.leg(phone, server, true)
	out := json.NewEncoder(os.Stdout)
	out.Encode(map[string]bool{"ready": true})
	in := bufio.NewScanner(os.Stdin)
	for in.Scan() {
		if in.Text() == "stats" {
			out.Encode(f.stats())
			continue
		}
		switch in.Text() {
		case "roam", "address":
			f.mu.Lock()
			// Allow queued uplink packets to finish but drop all replies
			// sent to the old tuple, including path validation traffic.
			client.down.generation++
			clear(client.routes)
			if in.Text() == "address" {
				host := netip.IPv6Loopback()
				if client.destination.Addr().Is6() {
					host = netip.AddrFrom4([4]byte{127, 0, 0, 1})
				}
				client.destination = netip.AddrPortFrom(host, uint16(server))
			}
			f.mu.Unlock()
		case "block", "unblock":
			f.block(in.Text() == "block")
		default:
			log.Fatal("expected stats, roam, address, block or unblock")
		}
		out.Encode(map[string]bool{"ok": true})
	}
}

func validPort(port int) bool { return port > 0 && port <= 65535 }
