//go:build windows && voice

package main

// TLS front end for one local LiveKit child. Private keys never leave memory.
// Reset only this proxy's sessions to exercise real SDK reconnect handling.

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"regexp"
	"sync"
	"sync/atomic"
	"time"
)

type signalProxy struct {
	server *localSFU
	net.Listener
	roots    []byte
	active   sync.Map
	accepted atomic.Uint64
}

func startSignal(s *localSFU) (*signalProxy, error) {
	now := time.Now()
	ca := &x509.Certificate{
		SerialNumber: big.NewInt(1), NotBefore: now.Add(-time.Minute), NotAfter: now.Add(8 * time.Minute),
		IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign,
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	root, err := x509.CreateCertificate(rand.Reader, ca, ca, &key.PublicKey, key)
	if err != nil {
		return nil, err
	}
	leaf := &x509.Certificate{
		SerialNumber: big.NewInt(2), NotBefore: ca.NotBefore, NotAfter: ca.NotAfter,
		IPAddresses: []net.IP{loop}, KeyUsage: x509.KeyUsageDigitalSignature,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	child, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	der, err := x509.CreateCertificate(rand.Reader, leaf, ca, &child.PublicKey, key)
	if err != nil {
		return nil, err
	}
	config := &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: child}}}
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: loop})
	if err != nil {
		return nil, err
	}
	p := &signalProxy{server: s, Listener: listener, roots: pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: root})}
	go func() {
		for {
			conn, err := listener.AcceptTCP()
			if err != nil {
				return
			}
			if !conn.RemoteAddr().(*net.TCPAddr).IP.Equal(loop) {
				_ = conn.Close()
				continue
			}
			p.active.Store(conn, true)
			go p.forward(conn, config)
		}
	}()
	return p, nil
}
func (p *signalProxy) forward(raw *net.TCPConn, config *tls.Config) {
	defer p.active.Delete(raw)
	defer raw.Close()
	_ = raw.SetDeadline(time.Now().Add(5 * time.Second))
	client := tls.Server(raw, config)
	if client.Handshake() != nil {
		return
	}
	_ = raw.SetDeadline(time.Time{})
	s := p.server
	if !ownsLoopback(s.cmd.Process.Pid, s.port, true) {
		return
	}
	upstream, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", s.port), time.Second)
	if err != nil {
		return
	}
	defer upstream.Close()
	p.accepted.Add(1)
	go func() { _, _ = io.Copy(client, upstream); _ = raw.Close() }()
	_, _ = io.Copy(upstream, client)
}

func (p *signalProxy) interrupt() {
	p.active.Range(func(key, value any) bool { _ = key.(*net.TCPConn).Close(); return true })
}

func (p *signalProxy) close() {
	_ = p.Listener.Close()
	p.interrupt()
}

var roomTrack = regexp.MustCompile("^TR_[a-zA-Z0-9_-]{1,96}$")

// Only two predeclared disposable identities, one single-use child and one of its two rooms.
// These credentials, unlike the join token, are never returned even on the pipe.
func (s *localSFU) moderate(room, op, track string) error {
	if !ownsLoopback(s.cmd.Process.Pid, s.port, true) {
		return denied
	}
	endpoint := "UpdateParticipant"
	body := map[string]any{"room": room, "identity": "fixture-a"}
	switch op {
	case "deny-a", "grant-a":
		body["permission"] = map[string]bool{"canSubscribe": true, "canPublish": op == "grant-a", "canPublishData": true}
	case "camera-a", "mic-a":
		source := "CAMERA"
		if op == "mic-a" {
			source = "MICROPHONE"
		}
		body["permission"] = map[string]any{"canSubscribe": true, "canPublish": true, "canPublishSources": []string{source}, "canPublishData": true}
	case "mute-a":
		// Extra SDK signal only. Never request remote unmute.
		if !roomTrack.MatchString(track) {
			return denied
		}
		endpoint = "MutePublishedTrack"
		body["track_sid"] = track
		body["muted"] = true
	case "remove-b":
		body["identity"] = "fixture-b"
		endpoint = "RemoveParticipant"
	default:
		return denied
	}
	payload, err := json.Marshal(body)
	if err != nil {
		return err
	}
	url := fmt.Sprintf("http://127.0.0.1:%d/twirp/livekit.RoomService/%s", s.port, endpoint)
	request, err := http.NewRequest("POST", url, bytes.NewReader(payload))
	if err != nil {
		return err
	}
	request.Header.Set("Content-Type", "application/json")
	grant := localGrant(s.key, s.secret, "fixture-moderator", map[string]any{"room": room, "roomAdmin": true})
	request.Header.Set("Authorization", "Bearer "+grant)
	transport := &http.Transport{DisableKeepAlives: true}
	client := http.Client{Timeout: 4 * time.Second, Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return denied }}
	response, err := client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return denied
	}
	return nil
}
