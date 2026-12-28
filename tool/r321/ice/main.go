// Independent LiveKit publishers/subscribers for one ephemeral loopback room.
// Each process receives a room-scoped grant through stdin. No audio devices.
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"strings"
	"sync/atomic"
	"time"

	"github.com/livekit/protocol/livekit"
	lk "github.com/livekit/server-sdk-go/v2"
	"github.com/pion/interceptor"
	"github.com/pion/opus"
	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"
)

var (
	received, payload, decoded, hz1000, hz1600, invalid, subscribed, muted, unsubscribed, sent atomic.Int64
	disconnected                                                                               atomic.Bool
)

type recorder struct{ interceptor.NoOp }
type meter struct{}

func (meter) NewInterceptor(string) (interceptor.Interceptor, error) { return &recorder{}, nil }
func (*recorder) BindLocalStream(info *interceptor.StreamInfo, next interceptor.RTPWriter) interceptor.RTPWriter {
	if !strings.EqualFold(info.MimeType, webrtc.MimeTypeOpus) {
		return next
	}
	return interceptor.RTPWriterFunc(func(h *rtp.Header, p []byte, a interceptor.Attributes) (int, error) {
		n, e := next.Write(h, p, a)
		if e == nil && n > 0 {
			sent.Add(1)
		}
		return n, e
	})
}

type source struct {
	frames    [][][]byte
	channel   atomic.Int32
	generated atomic.Uint64
	closed    atomic.Bool
}

func (*source) OnBind() error   { return nil }
func (*source) OnUnbind() error { return nil }
func (s *source) Close() error  { s.closed.Store(true); return nil }
func (s *source) NextSample(ctx context.Context) (media.Sample, error) {
	if s.closed.Load() || ctx.Err() != nil {
		return media.Sample{}, io.EOF
	}
	frames := s.frames[s.channel.Load()]
	next := s.generated.Add(1) - 1
	return media.Sample{Data: frames[next%uint64(len(frames))], Duration: 20 * time.Millisecond}, nil
}

// Fixed spectrum checks with a 700 Hz rejection bin. An arriving packet only
// counts as a tone after independent decoding and positive amplitude checks.
func level(buf []int16, hz float64) float64 {
	var x, y float64
	for i, v := range buf {
		si, co := math.Sincos(2 * math.Pi * hz * float64(i) / 48000)
		x += float64(v) * si
		y += float64(v) * co
	}
	return 2 * math.Hypot(x, y) / float64(len(buf))
}

func consume(track *webrtc.TrackRemote) {
	if !strings.EqualFold(track.Codec().MimeType, webrtc.MimeTypeOpus) {
		invalid.Add(1)
		return
	}
	d := opus.NewDecoder()
	samples := make([]int16, 5760)
	for {
		p, _, e := track.ReadRTP()
		if e != nil {
			return
		}
		received.Add(1)
		payload.Add(int64(len(p.Payload)))
		n, e := d.DecodeToInt16(p.Payload, samples)
		if e != nil || n < 480 {
			invalid.Add(1)
			continue
		}
		decoded.Add(1)
		a, b, c := level(samples[:n], 1000), level(samples[:n], 1600), level(samples[:n], 700)
		if a > 800 && a > 4*math.Max(b, c) {
			hz1000.Add(1)
		}
		if b > 800 && b > 4*math.Max(a, c) {
			hz1600.Add(1)
		}
	}
}

type input struct {
	Command string
	Address string
	Grant   string
	Frames  [][][]byte
}

func run() error {
	if len(os.Args) != 2 || (os.Args[1] != "tx" && os.Args[1] != "rx") {
		return fmt.Errorf("role")
	}
	var reconnected, reconnecting atomic.Int64
	scan := json.NewDecoder(os.Stdin)
	reply := json.NewEncoder(os.Stdout)
	cb := lk.NewRoomCallback()
	cb.OnReconnected = func() { reconnected.Add(1) }
	cb.OnReconnecting = func() { reconnecting.Add(1) }
	cb.OnSignalReconnecting = func() { reconnecting.Add(1) }
	cb.OnTrackSubscribed = func(t *webrtc.TrackRemote, _ *lk.RemoteTrackPublication, _ *lk.RemoteParticipant) {
		subscribed.Add(1)
		go consume(t)
	}
	cb.OnTrackUnsubscribed = func(*webrtc.TrackRemote, *lk.RemoteTrackPublication, *lk.RemoteParticipant) { unsubscribed.Add(1) }
	cb.OnTrackMuted = func(lk.TrackPublication, lk.Participant) { muted.Add(1) }
	cb.OnDisconnected = func() { disconnected.Store(true) }
	var room *lk.Room
	var pub *lk.LocalTrackPublication
	var track *lk.LocalTrack
	var src source
	var err error
	for {
		var req input
		if e := scan.Decode(&req); e != nil {
			return e
		}
		switch req.Command {
		case "join":
			if room != nil || !strings.HasPrefix(req.Address, "ws://127.0.0.1:") {
				return fmt.Errorf("join")
			}
			room, err = lk.ConnectToRoomWithToken(req.Address, req.Grant, cb,
				lk.WithAutoSubscribe(true), lk.WithInterceptors([]interceptor.Factory{meter{}}), lk.WithIncludeDefaultInterceptors(true))
			if err != nil {
				return fmt.Errorf("connect")
			}
		case "enable":
			if track != nil || len(req.Frames) != 2 || len(req.Frames[0]) < 100 || len(req.Frames[1]) < 100 {
				return fmt.Errorf("tone")
			}
			src.frames = req.Frames
			track, err = lk.NewLocalTrack(webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeOpus, ClockRate: 48000, Channels: 2})
			if err != nil {
				return fmt.Errorf("track")
			}
			pub, err = room.LocalParticipant.PublishTrack(track, &lk.TrackPublicationOptions{Name: "synthetic", Source: livekit.TrackSource_MICROPHONE})
			if err != nil {
				return fmt.Errorf("publish")
			}
			if track.StartWrite(&src, nil) != nil {
				return fmt.Errorf("write")
			}
		case "mute":
			if pub == nil {
				return fmt.Errorf("mute")
			}
			pub.SetMuted(true)
		case "resume":
			if pub == nil {
				return fmt.Errorf("resume")
			}
			src.channel.Store(1)
			pub.SetMuted(false)
		case "stats":
		case "exit":
			if track != nil {
				if track.Close() != nil {
					return fmt.Errorf("close")
				}
			}
			if room != nil {
				room.Disconnect()
			}
		default:
			return fmt.Errorf("unknown")
		}
		status := map[string]any{
			"reconnecting": reconnecting.Load(), "reconnected": reconnected.Load(), "published": pub != nil, "localMuted": pub != nil && pub.IsMuted(),
			"connected": !disconnected.Load(), "closed": src.closed.Load(),
			"generated": src.generated.Load(), "txPackets": sent.Load(), "rxPackets": received.Load(),
			"bytes": payload.Load(), "decoded": decoded.Load(), "invalid": invalid.Load(),
			"hz1000": hz1000.Load(), "hz1600": hz1600.Load(), "subscribed": subscribed.Load(),
			"unsubscribed": unsubscribed.Load(), "remoteMuted": muted.Load(),
		}
		if e := reply.Encode(status); e != nil {
			return e
		}
		if req.Command == "exit" {
			return nil
		}
	}
}
func main() {
	if e := run(); e != nil {
		if e != io.EOF {
			reason := "control"
			switch e.Error() {
			case "connect", "track", "publish", "write", "close", "tone":
				reason = e.Error()
			}
			json.NewEncoder(os.Stdout).Encode(map[string]string{"failed": reason})
		}
		os.Exit(1)
	}
}
