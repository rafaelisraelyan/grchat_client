//go:build windows && voice

package main

// Uses only the module lock files already pinned at tool/r321/ice.
import (
	"bufio"
	"encoding/json"
	"net"
	"os"
	"strings"
)

func init() { voiceMode = runVoice }

func runVoice(host net.IP) error {
	s, info, err := startSFU()
	if err != nil {
		return err
	}
	defer s.close()
	signal, err := startSignal(s)
	if err != nil {
		return err
	}
	defer signal.close()
	relays := map[string]*relay{}
	for _, name := range []string{"udp", "tcp"} {
		path, err := startRelay(host, name, s)
		if err != nil {
			return err
		}
		defer path.close()
		path.f.duplex.Store(true)
		path.f.paused.Store(name == "tcp")
		relays[name] = path
		info[name] = path.config
	}
	info["port"] = signal.Addr().(*net.TCPAddr).Port
	info["roots"] = string(signal.roots)
	info["room"] = s.room
	// A second lease isolates the ordinary group from the channel's ACLs.
	groupID := token()
	groupRoom := "grchat_" + groupID
	info["groupID"] = groupID
	info["groupTokens"] = []string{
		roomToken(s.key, s.secret, groupRoom, "fixture-a"),
		roomToken(s.key, s.secret, groupRoom, "fixture-b"),
	}
	out := json.NewEncoder(os.Stdout)
	if err = out.Encode(info); err != nil {
		return err
	}
	peers := map[int]*publisher{}
	defer func() {
		for _, p := range peers {
			p.close()
		}
	}()
	in := bufio.NewScanner(os.Stdin)
	in.Buffer(make([]byte, 4096), 256*1024)
	for in.Scan() {
		var q voiceRequest
		if json.Unmarshal(in.Bytes(), &q) != nil {
			return denied
		}
		response := result{}
		var fault error
		switch q.Op {
		case "close":
			return nil
		case "stats", "pause", "path":
			if q.Op != "stats" {
				if q.Op == "path" && relays[q.Path] == nil {
					return denied
				}
				for key, r := range relays {
					r.f.paused.Store(q.Op == "pause" || q.Path != key)
				}
			}
			for key, r := range relays {
				response[key] = r.f.counters()
			}
			response["accepted"] = signal.accepted.Load()
		case "cut":
			signal.interrupt()
		case "deny-a", "grant-a", "mic-a", "camera-a", "mute-a", "remove-b":
			fault = s.moderate(s.room, q.Op, q.Track)
		case "group-deny-a", "group-grant-a", "group-camera-a", "group-mic-a":
			fault = s.moderate(groupRoom, strings.TrimPrefix(q.Op, "group-"), "")
		case "create":
			if peers[q.ID] != nil || len(peers) >= 4 || q.ID < 1 || q.ID > 32 {
				return denied
			}
			var p *publisher
			p, fault = newPublisher(q.Path, relays[q.Path])
			if fault == nil {
				peers[q.ID] = p
			}
		case "destroy":
			if p := peers[q.ID]; p != nil {
				p.close()
				delete(peers, q.ID)
			}
		case "poll":
			events := map[int][]result{}
			for id, p := range peers {
				if e := p.drain(); len(e) > 0 {
					events[id] = e
				}
			}
			response["events"] = events
		default:
			p := peers[q.ID]
			if p == nil {
				fault = denied
			} else {
				response, fault = p.execute(q)
			}
		}
		if fault != nil {
			response = result{"refused": true}
		}
		if err = out.Encode(response); err != nil {
			return err
		}
	}
	return in.Err()
}
