//go:build windows && voice

package main

import (
	"crypto/tls"
	"crypto/x509"
	"net"
	"os"
	"os/exec"
	"testing"
	"time"
)

func TestCandidateAllowlist(t *testing.T) {
	for candidate, want := range map[string]bool{
		"candidate:1 1 udp 1000 127.0.0.1 54112 typ host":       true,
		"candidate:1 1 UDP 1000 127.0.0.1 54142 typ host":       true,
		"candidate:1 1 udp 1000 127.0.0.1 54143 typ host":       false,
		"candidate:1 1 udp 1000 127.0.0.2 54112 typ host":       false,
		"candidate:1 1 udp 1000 fixture.invalid 54112 typ host": false,
		"candidate:1 1 udp 1000 192.0.2.1 54112 typ host":       false,
		"candidate:1 1 tcp 1000 127.0.0.1 54112 typ host":       false,
		"": false,
	} {
		if validCandidate(candidate) != want {
			t.Error("wrong candidate verdict")
		}
	}
	if synthetic.MatchString("real") || synthetic.MatchString("qa-zero-3\n") || !synthetic.MatchString("qa-zero-1") {
		t.Fatal("source allowlist")
	}
	if roomTrack.MatchString("") || roomTrack.MatchString("TR_x/other") || roomTrack.MatchString("TR_x\n") || !roomTrack.MatchString("TR_Test1") {
		t.Fatal("mute target allowlist")
	}
}

func TestTemporaryWssTrust(t *testing.T) {
	backend, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: loop})
	if err != nil {
		t.Fatal("backend")
	}
	defer backend.Close()
	f := &localSFU{cmd: &exec.Cmd{Process: &os.Process{Pid: os.Getpid()}}, port: backend.Addr().(*net.TCPAddr).Port}
	front, err := startSignal(f)
	if err != nil {
		t.Fatal("proxy")
	}
	defer front.close()
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(front.roots) {
		t.Fatal("temporary root")
	}
	for _, test := range []struct {
		name    string
		trusted *x509.CertPool
		ok      bool
	}{
		{"127.0.0.1", x509.NewCertPool(), false},
		{"invalid.invalid", roots, false},
		{"127.0.0.1", roots, true},
	} {
		c, err := tls.DialWithDialer(&net.Dialer{Timeout: time.Second * 2}, "tcp4", front.Addr().String(), &tls.Config{RootCAs: test.trusted, ServerName: test.name, MinVersion: tls.VersionTLS12})
		if (err == nil) != test.ok {
			t.Fatal("unexpected WSS certificate acceptance")
		}
		if c != nil {
			_ = c.Close()
		}
	}
}

func TestRetiredCandidateNeverGrantsAccess(t *testing.T) {
	f := &fixture{host: loop}
	f.duplex.Store(true)
	f.sfu.Store(&localSFU{cmd: &exec.Cmd{Process: &os.Process{Pid: -1}}})
	g := &udpGate{f: f, allocation: true}
	g.seen.Store(1)
	for _, port := range []int{firstPort, firstPort + 1, lastPort + 1} {
		if g.allowed(&net.UDPAddr{IP: loop, Port: port}) {
			t.Fatal("unowned port accepted")
		}
	}
	if f.retired.Load() != 1 {
		t.Fatal("only a prior peer port may be classified as retired")
	}
}
