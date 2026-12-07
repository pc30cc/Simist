package server

import (
	"net/http/httptest"
	"testing"

	"github.com/pc30cc/simist/services/api/internal/config"
)

// The proxy (infrastructure/coolify/Caddyfile) sends the visitor as the right-most X-Forwarded-For entry; each visitor
// must get its own rate-limit bucket, and a value that is not an address falls back to the peer.
func TestClientIP(t *testing.T) {
	s := &Server{cfg: config.Config{TrustProxy: true}}
	for _, c := range []struct{ xff, want string }{
		{"203.0.113.7", "203.0.113.7"},
		{"198.51.100.1, 203.0.113.8", "203.0.113.8"},
		{"2001:db8::1", "2001:db8::1"},
		{"not-an-ip", "10.0.1.9"},
		{"", "10.0.1.9"},
	} {
		r := httptest.NewRequest("GET", "/", nil)
		r.RemoteAddr = "10.0.1.9:5000"
		if c.xff != "" {
			r.Header.Set("X-Forwarded-For", c.xff)
		}
		if got := s.clientIP(r); got != c.want {
			t.Errorf("X-Forwarded-For %q: got %q, want %q", c.xff, got, c.want)
		}
	}
	s.cfg.TrustProxy = false
	r := httptest.NewRequest("GET", "/", nil)
	r.RemoteAddr = "10.0.1.9:5000"
	r.Header.Set("X-Forwarded-For", "203.0.113.7")
	if got := s.clientIP(r); got != "10.0.1.9" {
		t.Errorf("untrusted proxy header used: %q", got)
	}
}

func TestLimitKeyGroupsIPv6By64(t *testing.T) {
	if limitKey("2001:db8:1:2:aaaa::1") != limitKey("2001:db8:1:2:bbbb::9") {
		t.Fatal("two addresses of one /64 must share a rate-limit bucket")
	}
	if limitKey("2001:db8:1:2::1") == limitKey("2001:db8:1:3::1") {
		t.Fatal("different /64s must not share a bucket")
	}
	if limitKey("203.0.113.7") != "203.0.113.7" {
		t.Fatal("IPv4 unchanged")
	}
}
