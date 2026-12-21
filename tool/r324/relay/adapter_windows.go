package main

import (
	"errors"
	"net"
	"os"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Never accept an address or interface name from the caller. In addition to
// this allowlist the launcher checks for a local /32 route on the same adapter.
// Only the TURN control socket is bound here. Allocations stay on 127.0.0.1.
func localAdapter() (net.IP, error) {
	size := uint32(16 * 1024)
	for size <= 1024*1024 {
		buf := make([]byte, size)
		first := (*windows.IpAdapterAddresses)(unsafe.Pointer(&buf[0]))
		err := windows.GetAdaptersAddresses(windows.AF_INET, windows.GAA_FLAG_INCLUDE_GATEWAYS, 0, first, &size)
		if errors.Is(err, windows.ERROR_BUFFER_OVERFLOW) {
			continue
		}
		if err != nil {
			return nil, err
		}
		var host net.IP
		for a := first; a != nil; a = a.Next {
			if a.OperStatus != windows.IfOperStatusUp || a.FirstGatewayAddress != nil ||
				!strings.Contains(strings.ToLower(windows.UTF16PtrToString(a.Description)), "hyper-v") ||
				!strings.HasPrefix(strings.ToLower(windows.UTF16PtrToString(a.FriendlyName)), "vethernet (") {
				continue
			}
			for u := a.FirstUnicastAddress; u != nil; u = u.Next {
				ip := u.Address.IP().To4()
				if ip == nil || !ip.IsPrivate() || ip.IsLoopback() {
					continue
				}
				if host != nil {
					return nil, errors.New("ambiguous virtual IPv4")
				}
				host = append(net.IP(nil), ip...)
			}
		}
		if host != nil && host.String() == os.Getenv("GRCHAT_QA_LOCAL_V4") {
			return host, nil
		}
		break
	}
	return nil, errors.New("no isolated Hyper-V endpoint")
}
