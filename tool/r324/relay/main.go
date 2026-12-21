//go:build windows

// An ephemeral, pipe-controlled TURN fixture. No external targets, file logging,
// ordinary LAN adapter or wildcard socket. Payloads and SDP are never stored.
package main

import (
	"bufio"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pion/logging"
	"github.com/pion/turn/v5"
)

var (
	loop    = net.IPv4(127, 0, 0, 1)
	denied  = errors.New("outside the fixture")
	badPipe = errors.New("pipe transport required")
	badHost = errors.New("host-only interface missing")
)

type fixture struct {
	retired                                                                    atomic.Uint64
	host                                                                       net.IP
	sfu                                                                        atomic.Pointer[localSFU]
	ports                                                                      sync.Map
	duplex                                                                     atomic.Bool
	paused                                                                     atomic.Bool
	control, allocations, permissions, packets, bytes, media, dropped, refused atomic.Uint64
}

func (f *fixture) local(a net.Addr) bool {
	switch addr := a.(type) {
	case *net.UDPAddr:
		return addr.IP.Equal(f.host)
	case *net.TCPAddr:
		return addr.IP.Equal(f.host)
	}
	return false
}

// A private IPv4 address alone is insufficient. Only the exact same host
// may reach the TURN parser, even on a host-only virtual switch.
type tcpGate struct {
	net.Listener
	f *fixture
}

func (l *tcpGate) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		if l.f.local(c.RemoteAddr()) && l.f.local(c.LocalAddr()) {
			l.f.control.Add(1)
			return c, nil
		}
		l.f.refused.Add(1)
		_ = c.Close()
	}
}

type udpGate struct {
	net.PacketConn
	f          *fixture
	allocation bool
	seen       atomic.Uint32
}

func (c *udpGate) allowed(a net.Addr) bool {
	if !c.allocation {
		return c.f.local(a)
	}
	dest, ok := a.(*net.UDPAddr)
	if !ok || !dest.IP.Equal(loop) {
		return false
	}
	if s := c.f.sfu.Load(); s != nil {
		if !c.f.duplex.Load() || dest.Port < firstPort || dest.Port > lastPort {
			return s.allows(dest.Port)
		}
		// Record late packets after the SFU retired a port used by this exact
		// allocation. This is diagnostic only. Never reuse past ownership.
		bit := uint32(1) << uint(dest.Port-firstPort)
		if s.allows(dest.Port) {
			c.seen.Or(bit)
			return true
		}
		if c.seen.Load()&bit != 0 {
			c.f.retired.Add(1)
		}
		return false
	}
	_, owned := c.f.ports.Load(dest.Port)
	return owned
}
func (c *udpGate) ReadFrom(buf []byte) (int, net.Addr, error) {
	for {
		n, from, err := c.PacketConn.ReadFrom(buf)
		if err != nil {
			return n, from, err
		}
		if !c.allowed(from) {
			c.f.refused.Add(1)
			continue
		}
		if c.allocation && c.f.duplex.Load() && c.f.paused.Load() {
			c.f.dropped.Add(1)
			continue
		}
		if !c.allocation {
			c.f.control.Add(1)
		}
		return n, from, nil
	}
}
func (c *udpGate) WriteTo(buf []byte, to net.Addr) (int, error) {
	if !c.allowed(to) {
		c.f.refused.Add(1)
		return 0, denied
	}
	if c.allocation && c.f.paused.Load() {
		c.f.dropped.Add(1)
		return len(buf), nil
	}
	n, err := c.PacketConn.WriteTo(buf, to)
	if c.allocation && err == nil && n > 0 {
		c.f.packets.Add(1)
		c.f.bytes.Add(uint64(n))
		// Count only the visible RTP header shape. Actual media is confirmed
		// independently through WebRTC receiver statistics on both peers.
		if n >= 12 && buf[0]>>6 == 2 && (buf[1] < 192 || buf[1] > 223) {
			c.f.media.Add(1)
		}
	}
	return n, err
}
func (c *udpGate) Close() error {
	if c.allocation {
		c.f.ports.Delete(c.LocalAddr().(*net.UDPAddr).Port)
	}
	return c.PacketConn.Close()
}

func (f *fixture) Validate() error {
	if !f.host.Equal(loop) && !f.host.IsPrivate() {
		return denied
	}
	return nil
}
func (f *fixture) AllocatePacketConn(info turn.AllocateListenerConfig) (net.PacketConn, net.Addr, error) {
	if info.Network != "udp4" || info.RequestedPort != 0 {
		return nil, nil, denied
	}
	pc, err := net.ListenUDP("udp4", &net.UDPAddr{IP: loop})
	if err != nil {
		return nil, nil, err
	}
	addr := pc.LocalAddr().(*net.UDPAddr)
	f.ports.Store(addr.Port, true)
	return &udpGate{PacketConn: pc, f: f, allocation: true}, addr, nil
}

// TCP as the TURN control transport is supported. TURN TCP relay allocations
// and dialing arbitrary endpoints from this process are explicitly disabled.
func (*fixture) AllocateListener(turn.AllocateListenerConfig) (net.Listener, net.Addr, error) {
	return nil, nil, denied
}
func (*fixture) AllocateConn(turn.AllocateConnConfig) (net.Conn, error) { return nil, denied }

func token() string {
	var secret [24]byte
	rand.Read(secret[:])
	return hex.EncodeToString(secret[:])
}

type relay struct {
	f      *fixture
	server *turn.Server
	socket io.Closer
	config map[string]any
}

func (r *relay) close() {
	_ = r.server.Close()
	_ = r.socket.Close()
}

func (f *fixture) counters() map[string]uint64 {
	return map[string]uint64{
		"contacts": f.control.Load(), "allocations": f.allocations.Load(), "permissions": f.permissions.Load(),
		"packets": f.packets.Load(), "bytes": f.bytes.Load(), "rtp": f.media.Load(),
		"dropped": f.dropped.Load(), "refused": f.refused.Load(), "retired": f.retired.Load(),
	}
}

// Only the optional "voice" build links a synthetic audio source.
var voiceMode func(net.IP) error

func startRelay(host net.IP, kind string, sfu *localSFU) (*relay, error) {
	f := &fixture{host: host}
	f.sfu.Store(sfu)
	user, pass := token(), token()
	const realm = "local.invalid"
	factory := logging.NewDefaultLoggerFactory()
	factory.Writer = io.Discard
	cfg := turn.ServerConfig{
		Realm:         realm,
		LoggerFactory: factory,
		AuthHandler: func(r *turn.RequestAttributes) (string, []byte, bool) {
			if r.Username != user || r.Realm != realm || !f.local(r.SrcAddr) {
				return "", nil, false
			}
			return user, turn.GenerateAuthKey(user, realm, pass), true
		},
		EventHandler: turn.EventHandler{
			OnAllocationCreated: func(net.Addr, net.Addr, string, string, string, net.Addr, int) { f.allocations.Add(1) },
			OnPermissionCreated: func(net.Addr, net.Addr, string, string, string, net.Addr, net.IP) { f.permissions.Add(1) },
		},
	}
	permission := func(client net.Addr, peer net.IP) bool { return f.local(client) && peer.Equal(loop) }
	var port int
	var socket io.Closer
	switch kind {
	case "udp":
		conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: host})
		if err != nil {
			return nil, err
		}
		socket = conn
		port = conn.LocalAddr().(*net.UDPAddr).Port
		cfg.PacketConnConfigs = []turn.PacketConnConfig{{
			PacketConn: &udpGate{PacketConn: conn, f: f}, RelayAddressGenerator: f, PermissionHandler: permission,
		}}
	case "tcp":
		l, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: host})
		if err != nil {
			return nil, err
		}
		socket = l
		port = l.Addr().(*net.TCPAddr).Port
		cfg.ListenerConfigs = []turn.ListenerConfig{{
			Listener: &tcpGate{l, f}, RelayAddressGenerator: f, PermissionHandler: permission,
		}}
	default:
		return nil, denied
	}
	server, err := turn.NewServer(cfg)
	if err != nil {
		_ = socket.Close()
		return nil, err
	}
	return &relay{f, server, socket, map[string]any{"port": port, "username": user, "credential": pass}}, nil
}

func run() error {
	if len(os.Args) != 3 {
		return denied
	}
	for _, fd := range []*os.File{os.Stdin, os.Stdout} {
		st, err := fd.Stat()
		if err != nil || st.Mode()&os.ModeNamedPipe == 0 {
			return badPipe
		}
	}
	host := loop
	switch os.Args[1] {
	case "loopback":
	case "virtual":
		var err error
		host, err = localAdapter()
		if err != nil {
			return badHost
		}
	default:
		return denied
	}
	if os.Args[2] == "voice" && voiceMode != nil && !host.Equal(loop) {
		return voiceMode(host)
	}
	r, err := startRelay(host, os.Args[2], nil)
	if err != nil {
		return err
	}
	defer r.close()
	f := r.f
	out := json.NewEncoder(os.Stdout)
	if err = out.Encode(r.config); err != nil {
		return err
	}
	in := bufio.NewScanner(os.Stdin)
	for in.Scan() {
		switch in.Text() {
		case "sfu":
			if f.sfu.Load() != nil || f.control.Load() != 0 || f.host.Equal(loop) {
				return denied
			}
			s, connection, err := startSFU()
			if err != nil {
				return err
			}
			defer s.close()
			f.sfu.Store(s)
			if err = out.Encode(connection); err != nil {
				return err
			}
			continue
		case "pause":
			f.paused.Store(true)
		case "resume":
			f.paused.Store(false)
		case "stats":
		case "close":
			return nil
		default:
			return denied
		}
		if err = out.Encode(f.counters()); err != nil {
			return err
		}
	}
	return in.Err()
}

func main() {
	time.AfterFunc(5*time.Minute, func() { os.Exit(3) })
	if err := run(); err != nil {
		// Only send a stable diagnostic class. Never expose socket addresses.
		switch err {
		case badPipe:
			os.Exit(4)
		case badHost:
			os.Exit(5)
		case denied:
			os.Exit(6)
		}
		os.Exit(2)
	}
}
