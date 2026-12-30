package main

import (
	"bytes"
	"crypto/ecdh"
	"crypto/rand"
	"net/netip"
	"testing"
	"time"

	"golang.zx2c4.com/wireguard/conn"
)

// Verify the observed outer source on the wire, independently of the test
// driver's application-level check for continuity across both changes.
func TestMigration(t *testing.T) {
	f := newFabric()
	phone, hub := &localBind{f: f, phone: true}, &localBind{f: f, hub: true}
	defer phone.Close()
	defer hub.Close()
	recvPhone, _, err := phone.Open(0)
	if err != nil {
		t.Fatal(err)
	}
	recvHub, _, err := hub.Open(0)
	if err != nil {
		t.Fatal(err)
	}
	p, h := phone.sockets.Load(), hub.sockets.Load()
	f.connect(address(p[0]), address(h[0]), netip.AddrPort{})
	f.addPaths(phone, hub)
	dest := &conn.StdNetEndpoint{AddrPort: address(h[0])}
	app := peer{bind: phone}
	data := [][]byte{{42}}
	for step, index := range []int{0, 1, 3, 2, 0} {
		if step > 0 {
			old := address(p[phone.active.Load()])
			app.roam(step%2 == 0)
			// Until the hub learns the new endpoint, its packets still
			// target the old one. Those replies must be lost.
			if err := hub.Send(data, &conn.StdNetEndpoint{AddrPort: old}); err != nil {
				t.Fatal(err)
			}
			if got := f.stats().Dropped; got != int64(step) {
				t.Fatalf("retired path still reachable at step %d", step)
			}
		}
		if err := phone.Send(data, dest); err != nil {
			t.Fatal(err)
		}
		family := index / 2
		h[family].SetReadDeadline(time.Now().Add(time.Second))
		sizes, eps := make([]int, 1), make([]conn.Endpoint, 1)
		if _, err := recvHub[family](data, sizes, eps); err != nil {
			t.Fatal(err)
		}
		if got := eps[0].(*conn.StdNetEndpoint).AddrPort; got != address(p[index]) {
			t.Fatalf("received %v, want %v", got, address(p[index]))
		}
		if err := hub.Send(data, eps[0]); err != nil {
			t.Fatal(err)
		}
		p[index].SetReadDeadline(time.Now().Add(time.Second))
		if _, err := recvPhone[index](data, sizes, eps); err != nil {
			t.Fatal(err)
		}
	}
	f.block(true)
	if err := phone.Send(data, dest); err != nil {
		t.Fatal(err)
	}
	if stats := f.stats(); stats.Packets != 15 || stats.Dropped != 5 || stats.Phone != 15 || stats.Mac != 0 {
		t.Fatal(stats)
	}
}

func TestRetiredReplies(t *testing.T) {
	// Simulate a queued reply and a later reply from a retired QUIC
	// mapping. Both would reach the same local socket as the live one.
	f := newFabric()
	down := &link{phone: true, queue: make(chan packet, 2)}
	front, phone := must(listen(0)), must(listen(0))
	defer front.Close()
	defer phone.Close()
	old := down.generation
	for i := range 2 {
		if err := f.forward(down, front, address(phone), []byte{42}, old); err != nil {
			t.Fatal(err)
		}
		if i == 0 {
			down.generation++
		}
	}
	for range 2 {
		if err := f.deliver(down, <-down.queue); err != nil {
			t.Fatal(err)
		}
	}
	if got := f.stats(); got.Packets != 2 || got.Dropped != 2 {
		t.Fatal(got)
	}
}

func TestRestartHub(t *testing.T) {
	f := newFabric()
	key := must(ecdh.X25519().GenerateKey(rand.Reader))
	hub := newPeer(f, netip.Addr{}, key, 0)
	phone, mac := newPeer(f, phoneIP, nil, 0), newPeer(f, macIP, nil, 0)
	defer phone.wg.Close()
	defer mac.wg.Close()
	f.connect(phone.addr, hub.addr, mac.addr)
	f.addPaths(phone.bind, hub.bind)
	hub.add(phone, phoneIP)
	hub.add(mac, macIP)
	phone.add(hub, macIP)
	mac.add(hub, phoneIP)
	phone.roam(true)
	beforePhone, beforeMac := phone.bind.sockets.Load(), mac.bind.sockets.Load()
	next := restartHub(hub, phone, mac, key)
	defer next.wg.Close()
	if next.wg == hub.wg || hub.bind.sockets.Load() != nil || next.addr != hub.addr ||
		!bytes.Equal(next.pub, hub.pub) || address(next.bind.sockets.Load()[1]).Port() != hub.addr.Port() {
		t.Fatal("hub did not restart with its original identity and ports")
	}
	if phone.bind.sockets.Load() != beforePhone || mac.bind.sockets.Load() != beforeMac || phone.bind.active.Load() != 2 {
		t.Fatal("endpoint changed during hub restart")
	}
}
