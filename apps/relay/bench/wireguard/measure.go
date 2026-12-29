package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"log"
	"math"
	"net"
	"net/netip"
	"os"
	"slices"
	"time"
)

// Echo an identical 64-byte datagram through the same four links. No
// retransmission at the application level. A missing echo counts as loss.
type result struct {
	Received int      `json:"received"`
	ColdMs   *float64 `json:"coldMs"`
	P50      float64  `json:"p50"`
	P95      float64  `json:"p95"`
	P99      float64  `json:"p99"`
	Traffic  counters `json:"traffic"`
}

func millis(start time.Time) float64 {
	return float64(time.Since(start)) / float64(time.Millisecond)
}

type sendPacket func([]byte) error

func echo(receiver net.PacketConn, send sendPacket, seq int, timeout time.Duration) *float64 {
	var payload, back [64]byte
	binary.BigEndian.PutUint64(payload[:], uint64(seq))
	start := time.Now()
	if err := receiver.SetReadDeadline(start.Add(timeout)); err != nil {
		log.Fatal(err)
	}
	if err := send(payload[:]); err != nil {
		log.Fatal(err)
	}
	for {
		n, _, err := receiver.ReadFrom(back[:])
		if e, ok := err.(net.Error); ok && e.Timeout() {
			return nil
		}
		if err != nil {
			log.Fatal(err)
		}
		if bytes.Equal(back[:n], payload[:]) {
			ms := millis(start)
			return &ms
		}
	}
}

func diff(after, before counters) counters {
	return counters{after.Packets - before.Packets, after.Bytes - before.Bytes, after.Dropped - before.Dropped, after.Phone - before.Phone, after.Mac - before.Mac}
}
func series(f *fabric, s net.PacketConn, send sendPacket, n int) result {
	timeout := time.Duration(4*(*delay+*jitter)*float64(time.Millisecond)) + 300*time.Millisecond
	out := result{ColdMs: echo(s, send, 0, timeout+6*time.Second)}
	samples := make([]float64, 0, n)
	before := f.stats()
	for i := 1; i <= n; i++ {
		if t := echo(s, send, i, timeout); t != nil {
			samples = append(samples, *t)
		}
	}
	out.Traffic = diff(f.stats(), before)
	out.Received = len(samples)
	if len(samples) == 0 {
		log.Fatal("no UDP echoes")
	}
	slices.Sort(samples)
	quantile := func(p float64) float64 { return samples[int(math.Ceil(p*float64(len(samples))))-1] }
	out.P50, out.P95, out.P99 = quantile(.5), quantile(.95), quantile(.99)
	return out
}

func raw(n int) result {
	f := newFabric()
	p, h, m := must(listen(0)), must(listen(0)), must(listen(0))
	defer p.Close()
	defer h.Close()
	defer m.Close()
	f.connect(address(p), address(h), address(m))
	for _, s := range []*net.UDPConn{h, m} {
		go func() {
			var data [mtu]byte
			for {
				n, from, err := s.ReadFromUDPAddrPort(data[:])
				if err != nil {
					return
				}
				to := address(h)
				if s == h {
					switch from {
					case address(p):
						to = address(m)
					case address(m):
						to = address(p)
					default:
						continue
					}
				} else if from != address(h) {
					continue
				}
				if f.send(s, to, data[:n]) != nil {
					return
				}
			}
		}()
	}
	return series(f, p, func(data []byte) error { return f.send(p, address(h), data) }, n)
}

func measure(f *fabric, phone, hub, mac peer, n int) {
	baseline := raw(n)
	dest := netip.AddrPortFrom(macIP, 9000)
	server := must(mac.network.ListenUDPAddrPort(dest))
	client := must(phone.network.ListenUDPAddrPort(netip.AddrPortFrom(phoneIP, 9001)))
	go func() {
		var data [mtu]byte
		for {
			length, from, err := server.ReadFrom(data[:])
			if err != nil {
				return
			}
			if _, err := server.WriteTo(data[:length], from); err != nil {
				return
			}
		}
	}()
	send := func(data []byte) error {
		_, err := client.WriteTo(data, net.UDPAddrFromAddrPort(dest))
		return err
	}
	encrypted := series(f, client, send, n)
	// Change the outer source port only. The hub must learn it from the
	// next authenticated message without a fresh key or peer configuration.
	before := f.stats()
	start := time.Now()
	phone.roam(f, hub, mac)
	var roam *float64
	if echo(client, send, n+1, 2*time.Second) != nil {
		elapsed := millis(start)
		roam = &elapsed
	}
	json.NewEncoder(os.Stdout).Encode(map[string]any{
		"samples": n, "payload": 64, "delayMs": *delay, "jitterMs": *jitter, "mbps": *mbps, "loss": *loss, "seed": *seed,
		"raw": baseline, "wireguard": encrypted, "extraP50Ms": encrypted.P50 - baseline.P50,
		"roamMs": roam, "roamTraffic": diff(f.stats(), before),
	})
}
