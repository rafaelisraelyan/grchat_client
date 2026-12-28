//go:build windows && voice

package main

// The publisher accepts no audio input at all. The only possible payload is a
// 20 ms Opus silence packet. Subscribers are untouched Windows libwebrtc PCs.

import (
	"fmt"
	"io"
	"net"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pion/ice/v4"
	"github.com/pion/logging"
	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"
)

type result map[string]any

type voiceRequest struct {
	Op                      string
	ID                      int
	Path, Track, SDP, Label string
	Candidate               webrtc.ICECandidateInit
	Enabled, Restart        bool
}

var synthetic = regexp.MustCompile("^qa-zero-[0-9]+$")

type publisher struct {
	pc        *webrtc.PeerConnection
	sender    *webrtc.RTPSender
	ticks     sync.WaitGroup
	events    []result
	lock      sync.Mutex
	stop      chan struct{}
	tx        atomic.Uint64
	enabled   atomic.Bool
	relayOnly atomic.Bool
}

func (p *publisher) event(e result) {
	p.lock.Lock()
	defer p.lock.Unlock()
	if len(p.events) < 128 {
		p.events = append(p.events, e)
	}
}
func (p *publisher) drain() []result {
	p.lock.Lock()
	defer p.lock.Unlock()
	events := p.events
	p.events = nil
	return events
}

func newPublisher(path string, r *relay) (*publisher, error) {
	if r == nil || r.f.paused.Load() {
		return nil, denied
	}
	host := r.f.host
	se := webrtc.SettingEngine{}
	se.SetIPFilter(func(ip net.IP) bool { return host.Equal(ip) })
	se.SetRemoteIPFilter(func(ip net.IP) bool { return ip.Equal(loop) })
	se.SetICEMulticastDNSMode(ice.MulticastDNSModeDisabled)
	se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
	logger := logging.NewDefaultLoggerFactory()
	logger.Writer = io.Discard
	se.LoggerFactory = logger
	api := webrtc.NewAPI(webrtc.WithSettingEngine(se))
	target := fmt.Sprintf("turn:%s:%d?transport=%s", host, r.config["port"], path)
	pc, err := api.NewPeerConnection(webrtc.Configuration{
		ICETransportPolicy: webrtc.ICETransportPolicyRelay, ICEServers: []webrtc.ICEServer{{
			URLs: []string{target}, Username: r.config["username"].(string), Credential: r.config["credential"],
		}},
	})
	if err != nil {
		return nil, err
	}
	p := &publisher{pc: pc, stop: make(chan struct{})}
	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil {
			return
		}
		if c.Typ != webrtc.ICECandidateTypeRelay || !loop.Equal(net.ParseIP(c.Address)) {
			p.event(result{"invalid": true})
			return
		}
		p.event(result{"candidate": c.ToJSON()})
	})
	pc.OnICEConnectionStateChange(func(s webrtc.ICEConnectionState) { p.event(result{"ice": s.String()}) })
	pc.OnConnectionStateChange(func(s webrtc.PeerConnectionState) {
		if s == webrtc.PeerConnectionStateConnected {
			pair, err := pc.SCTP().Transport().ICETransport().GetSelectedCandidatePair()
			if err != nil || pair == nil || pair.Local.Typ != webrtc.ICECandidateTypeRelay || !loop.Equal(net.ParseIP(pair.Local.Address)) || !loop.Equal(net.ParseIP(pair.Remote.Address)) {
				p.event(result{"invalid": true})
				return
			}
			p.relayOnly.Store(true)
		} else {
			p.relayOnly.Store(false)
		}
		p.event(result{"pc": s.String()})
	})
	return p, nil
}
func (p *publisher) close() {
	p.enabled.Store(false)
	close(p.stop)
	p.ticks.Wait()
	_ = p.pc.Close()
}

func (p *publisher) silence(track *webrtc.TrackLocalStaticSample, stop <-chan struct{}) {
	defer p.ticks.Done()
	ticker := time.NewTicker(20 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-stop:
			return
		case <-ticker.C:
			if !p.enabled.Load() || !p.relayOnly.Load() {
				continue
			}
			err := track.WriteSample(media.Sample{Data: []byte{0xf8, 0xff, 0xfe}, Duration: 20 * time.Millisecond})
			if err == nil {
				p.tx.Add(1)
			} else {
				p.event(result{"invalid": true})
				return
			}
		}
	}
}

// No name resolution and no public candidate, even if a fixture were broken.
func validCandidate(s string) bool {
	words := strings.Fields(s)
	if len(words) < 8 || !strings.EqualFold(words[2], "udp") || words[4] != "127.0.0.1" {
		return false
	}
	port, err := strconv.Atoi(words[5])
	return err == nil && port >= firstPort && port <= lastPort
}
func (p *publisher) execute(q voiceRequest) (result, error) {
	out := result{}
	switch q.Op {
	case "channel":
		if q.Label != "_lossy" && q.Label != "_reliable" {
			return nil, denied
		}
		init := &webrtc.DataChannelInit{}
		if q.Label == "_lossy" {
			f, n := false, uint16(0)
			init.Ordered = &f
			init.MaxRetransmits = &n
		}
		ch, err := p.pc.CreateDataChannel(q.Label, init)
		if err != nil {
			return nil, err
		}
		ch.OnOpen(func() {
			id := ch.ID()
			if id != nil {
				p.event(result{"channel": q.Label, "index": *id})
			}
		})
	case "track":
		if !synthetic.MatchString(q.Track) || p.sender != nil {
			return nil, denied
		}
		track, err := webrtc.NewTrackLocalStaticSample(webrtc.RTPCodecCapability{
			MimeType: webrtc.MimeTypeOpus, ClockRate: 48000, Channels: 2,
		}, q.Track, "qa-stream")
		if err != nil {
			return nil, err
		}
		tr, err := p.pc.AddTransceiverFromTrack(track, webrtc.RTPTransceiverInit{Direction: webrtc.RTPTransceiverDirectionSendonly})
		if err != nil {
			return nil, err
		}
		p.sender = tr.Sender()
		p.enabled.Store(q.Enabled)
		go func(sender *webrtc.RTPSender) {
			for {
				if _, _, err := sender.ReadRTCP(); err != nil {
					return
				}
			}
		}(p.sender)
		p.ticks.Add(1)
		go p.silence(track, p.stop)
	case "unpublish":
		if p.sender != nil {
			p.enabled.Store(false)
			close(p.stop)
			p.ticks.Wait()
			p.stop = make(chan struct{})
			if err := p.pc.RemoveTrack(p.sender); err != nil {
				return nil, err
			}
			p.sender = nil
		}
	case "enabled":
		if p.sender == nil {
			return nil, denied
		}
		p.enabled.Store(q.Enabled)
	case "offer":
		offer, err := p.pc.CreateOffer(&webrtc.OfferOptions{ICERestart: q.Restart})
		if err != nil {
			return nil, err
		}
		out["sdp"] = offer.SDP
	case "local":
		if err := p.pc.SetLocalDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: q.SDP}); err != nil {
			return nil, err
		}
	case "remote":
		for _, line := range strings.Split(q.SDP, "\n") {
			if strings.HasPrefix(line, "a=candidate:") && !validCandidate(line) {
				return nil, denied
			}
		}
		if err := p.pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeAnswer, SDP: q.SDP}); err != nil {
			return nil, err
		}
	case "candidate":
		if q.Candidate.Candidate != "" && !validCandidate(q.Candidate.Candidate) {
			return nil, denied
		}
		if err := p.pc.AddICECandidate(q.Candidate); err != nil {
			return nil, err
		}
	case "sample":
		out["frames"] = p.tx.Load()
		out["relay"] = p.relayOnly.Load()
		out["active"] = p.enabled.Load()
	default:
		return nil, denied
	}
	return out, nil
}
