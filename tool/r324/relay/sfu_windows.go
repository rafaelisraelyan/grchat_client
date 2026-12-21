//go:build windows

package main

// Optional integration with the same pinned LiveKit binary as tool/r321/ice.
// Single-use room tokens cross the private fixture pipe only. All listening
// addresses, STUN targets and allowed media ports are local to this process tree.

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	serverSHA = "951f9466cd4450b3c3c7f1a5830a05a9bb97cc11d93cf1be9ebcd3b47cc316d1"
	firstPort = 54112
	lastPort  = 54142
)

var (
	ipHelper  = windows.NewLazySystemDLL("iphlpapi.dll")
	udpOwners = ipHelper.NewProc("GetExtendedUdpTable")
	tcpOwners = ipHelper.NewProc("GetExtendedTcpTable")
)

// Only accept rows of the exact 127.0.0.1 endpoint opened by our child. Never
// cache this result because a closed port can be reused by an unrelated app.
// Win32 MIB_UDPROW_OWNER_PID and MIB_TCPROW_OWNER_PID store ports in network
// byte order and process IDs in host order.
func ownsLoopback(pid, port int, tcp bool) bool {
	proc, kind, stride, offset := udpOwners, uintptr(1), 12, 0 // UDP_TABLE_OWNER_PID
	if tcp {
		proc, kind, stride, offset = tcpOwners, 3, 24, 4 // TCP_TABLE_OWNER_PID_LISTENER
	}
	var table [32768]byte
	size := uint32(len(table))
	status, _, _ := proc.Call(uintptr(unsafe.Pointer(&table[0])), uintptr(unsafe.Pointer(&size)), 0, windows.AF_INET, kind, 0)
	if status != 0 || size < 4 || size > uint32(len(table)) {
		return false
	}
	count := int(binary.LittleEndian.Uint32(table[:4]))
	if count < 0 || count > (int(size)-4)/stride {
		return false
	}
	for i := 0; i < count; i++ {
		row := table[4+i*stride : 4+(i+1)*stride]
		if int(binary.LittleEndian.Uint32(row[stride-4:])) == pid &&
			net.IP(row[offset:offset+4]).Equal(loop) &&
			int(binary.BigEndian.Uint16(row[offset+4:])) == port {
			return true
		}
	}
	return false
}

type localSFU struct {
	key, secret, room string
	port              int
	cmd               *exec.Cmd
	job               windows.Handle
	stun              *net.UDPConn
}

func (s *localSFU) close() {
	if s.cmd != nil && s.cmd.Process != nil {
		_ = s.cmd.Process.Kill()
		_ = s.cmd.Wait()
	}
	if s.job != 0 {
		_ = windows.CloseHandle(s.job)
	}
	if s.stun != nil {
		_ = s.stun.Close()
	}
}

func (s *localSFU) allows(port int) bool {
	return port >= firstPort && port <= lastPort && ownsLoopback(s.cmd.Process.Pid, port, false)
}

func roomToken(key, secret, room, id string) string {
	return localGrant(key, secret, id, map[string]any{"roomJoin": true, "room": room, "canPublish": true, "canSubscribe": true, "canPublishData": true})
}

func localGrant(key, secret, id string, grant map[string]any) string {
	now := time.Now().Unix()
	claims, _ := json.Marshal(map[string]any{
		"iss": key, "sub": id, "nbf": now - 5, "exp": now + 180,
		"video": grant,
	})
	b64 := base64.RawURLEncoding.EncodeToString
	body := b64([]byte("{\"alg\":\"HS256\",\"typ\":\"JWT\"}")) + "." + b64(claims)
	mac := hmac.New(sha256.New, []byte(secret))
	_, _ = mac.Write([]byte(body))
	return body + "." + b64(mac.Sum(nil))
}

func startSFU() (*localSFU, map[string]any, error) {
	path := os.Getenv("GRCHAT_QA_LIVEKIT_EXE")
	if !filepath.IsAbs(path) || filepath.Base(path) != "livekit-server.exe" {
		return nil, nil, denied
	}
	binaryFile, err := os.Open(path)
	if err != nil {
		return nil, nil, err
	}
	h := sha256.New()
	_, err = io.Copy(h, binaryFile)
	_ = binaryFile.Close()
	if err != nil || hex.EncodeToString(h.Sum(nil)) != serverSHA {
		return nil, nil, denied
	}
	s := &localSFU{}
	success := false
	defer func() {
		if !success {
			s.close()
		}
	}()
	// Keep the local STUN sink reserved so no third party receives probes.
	s.stun, err = net.ListenUDP("udp4", &net.UDPAddr{IP: loop})
	if err != nil {
		return nil, nil, err
	}
	reserved, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: loop})
	if err != nil {
		return nil, nil, err
	}
	port := reserved.Addr().(*net.TCPAddr).Port
	_ = reserved.Close()
	key, secret, room := "local"+token(), token(), token()
	spec := fmt.Sprintf("port: %d\nbind_addresses: ['127.0.0.1']\nkeys:\n  %s: %s\nrtc:\n"+
		"  node_ip: '127.0.0.1'\n  use_external_ip: false\n  enable_loopback_candidate: true\n"+
		"  stun_servers: ['%s']\n  ips:\n    includes: ['127.0.0.1/32']\n  tcp_port: 0\n"+
		"  udp_port: 0\n  port_range_start: %d\n  port_range_end: %d\n",
		port, key, secret, s.stun.LocalAddr(), firstPort, lastPort)
	s.job, err = windows.CreateJobObject(nil, nil)
	if err != nil {
		return nil, nil, err
	}
	var limits windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	limits.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	_, err = windows.SetInformationJobObject(s.job, windows.JobObjectExtendedLimitInformation, uintptr(unsafe.Pointer(&limits)), uint32(unsafe.Sizeof(limits)))
	if err != nil {
		return nil, nil, err
	}
	exe, err := os.Executable()
	if err != nil {
		return nil, nil, err
	}
	dir := filepath.Dir(exe)
	s.cmd = exec.Command(path)
	s.cmd.Dir = dir
	s.cmd.Env = []string{"SystemRoot=" + os.Getenv("SystemRoot"), "TEMP=" + dir, "TMP=" + dir, "APPDATA=" + dir,
		"LOCALAPPDATA=" + dir, "USERPROFILE=" + dir, "LIVEKIT_CONFIG=" + spec}
	s.cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	if err = s.cmd.Start(); err != nil {
		return nil, nil, err
	}
	pid := s.cmd.Process.Pid
	handle, err := windows.OpenProcess(windows.PROCESS_SET_QUOTA|windows.PROCESS_TERMINATE, false, uint32(pid))
	if err != nil {
		return nil, nil, err
	}
	defer windows.CloseHandle(handle)
	if err = windows.AssignProcessToJobObject(s.job, handle); err != nil {
		return nil, nil, err
	}
	for i := 0; i < 80; i++ {
		if ownsLoopback(pid, port, true) {
			s.key, s.secret, s.room, s.port = key, secret, room, port
			success = true
			return s, map[string]any{"port": port, "tokens": []string{
				roomToken(key, secret, room, "fixture-a"), roomToken(key, secret, room, "fixture-b"),
			}}, nil
		}
		time.Sleep(50 * time.Millisecond)
	}
	return nil, nil, denied
}
