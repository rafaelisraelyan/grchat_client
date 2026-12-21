//go:build windows

package main

import (
	"encoding/json"
	"io"
	"net"
	"os"
	"os/exec"
	"strconv"
	"testing"
	"time"

	"github.com/pion/logging"
	"github.com/pion/turn/v5"
)

// A fresh child exercises the actual executable's pipe-only boundary.
func TestFixtureChild(t *testing.T) {
	if os.Getenv("GRCHAT_QA_CHILD") != "yes" {
		return
	}
	os.Args = []string{"fixture", os.Getenv("GRCHAT_QA_BIND"), os.Getenv("GRCHAT_QA_TRANSPORT")}
	main()
	os.Exit(0)
}

func TestAllowlists(t *testing.T) {
	f := &fixture{host: loop}
	relay := &udpGate{f: f, allocation: true}
	f.ports.Store(49002, true)
	if !relay.allowed(&net.UDPAddr{IP: loop, Port: 49002}) ||
		relay.allowed(&net.UDPAddr{IP: loop, Port: 49003}) ||
		relay.allowed(&net.UDPAddr{IP: net.IPv4(127, 0, 0, 2), Port: 49002}) ||
		f.local(&net.UDPAddr{IP: net.IPv4(192, 0, 2, 1), Port: 12345}) {
		t.Fatal("address gate")
	}
}

func TestLoopbackOwnership(t *testing.T) {
	udp, err := net.ListenUDP("udp4", &net.UDPAddr{IP: loop})
	if err != nil {
		t.Fatal("UDP bind")
	}
	defer udp.Close()
	tcp, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: loop})
	if err != nil {
		t.Fatal("TCP bind")
	}
	defer tcp.Close()
	u, p := udp.LocalAddr().(*net.UDPAddr).Port, tcp.Addr().(*net.TCPAddr).Port
	if !ownsLoopback(os.Getpid(), u, false) || !ownsLoopback(os.Getpid(), p, true) ||
		ownsLoopback(-1, u, false) || ownsLoopback(-1, p, true) {
		t.Fatal("listener PID validation")
	}
}

func TestIndependentAllocations(t *testing.T) {
	modes := []string{"loopback"}
	if os.Getenv("GRCHAT_QA_LOCAL_V4") != "" {
		modes = append(modes, "virtual")
	}
	for _, mode := range modes {
		for _, transport := range []string{"udp", "tcp"} {
			t.Run(mode+"-"+transport, func(t *testing.T) {
				host := loop
				if mode == "virtual" {
					var err error
					host, err = localAdapter()
					if err != nil {
						t.Fatal("isolated virtual adapter unavailable")
					}
				}
				process := exec.Command(os.Args[0], "-test.run=^TestFixtureChild$")
				process.Env = append(os.Environ(), "GRCHAT_QA_CHILD=yes", "GRCHAT_QA_BIND="+mode, "GRCHAT_QA_TRANSPORT="+transport)
				input, _ := process.StdinPipe()
				output, _ := process.StdoutPipe()
				if err := process.Start(); err != nil {
					t.Fatal("start")
				}
				t.Cleanup(func() {
					_ = input.Close()
					if err := process.Wait(); err != nil {
						t.Error("fixture exit")
					}
				})
				var config struct {
					Port                 int
					Username, Credential string
				}
				if err := json.NewDecoder(output).Decode(&config); err != nil {
					t.Fatal("fixture setup")
				}
				addr := net.JoinHostPort(host.String(), strconv.Itoa(config.Port))
				factory := logging.NewDefaultLoggerFactory()
				factory.Writer = io.Discard
				open := func() net.PacketConn {
					var socket net.PacketConn
					var err error
					if transport == "udp" {
						socket, err = net.ListenUDP("udp4", &net.UDPAddr{IP: host})
					} else {
						var tcp *net.TCPConn
						tcp, err = net.DialTCP("tcp4", &net.TCPAddr{IP: host}, &net.TCPAddr{IP: host, Port: config.Port})
						if err == nil {
							socket = turn.NewSTUNConn(tcp)
						}
					}
					if err != nil {
						t.Fatal("connect")
					}
					t.Cleanup(func() { _ = socket.Close() })
					client, err := turn.NewClient(&turn.ClientConfig{
						STUNServerAddr: addr, TURNServerAddr: addr, Conn: socket,
						Username: config.Username, Password: config.Credential, Realm: "local.invalid",
						LoggerFactory: factory, RTO: 100 * time.Millisecond,
					})
					if err != nil {
						t.Fatal("create client")
					}
					t.Cleanup(client.Close)
					if client.Listen() != nil {
						t.Fatal("listen")
					}
					alloc, err := client.Allocate()
					if err != nil {
						t.Fatal("allocation failed")
					}
					if !alloc.LocalAddr().(*net.UDPAddr).IP.Equal(loop) {
						t.Fatal("non-loopback relay")
					}
					t.Cleanup(func() { _ = alloc.Close() })
					return alloc
				}
				a, b := open(), open()
				var buffer [32]byte
				for _, peers := range [][2]net.PacketConn{{a, b}, {b, a}} {
					from, to := peers[0], peers[1]
					// Establish permissions in both directions. The first packet can
					// precede permission creation and is deliberately disposable.
					for i := 0; i < 5; i++ {
						if _, err := from.WriteTo([]byte("control"), to.LocalAddr()); err != nil {
							t.Fatal("write")
						}
						if _, err := to.WriteTo([]byte("control"), from.LocalAddr()); err != nil {
							t.Fatal("reply")
						}
						_ = to.SetReadDeadline(time.Now().Add(300 * time.Millisecond))
						n, src, err := to.ReadFrom(buffer[:])
						if err == nil && src.String() == from.LocalAddr().String() && string(buffer[:n]) == "control" {
							break
						}
						if i == 4 {
							t.Fatal("no relayed traffic")
						}
					}
				}
			})
		}
	}
}
