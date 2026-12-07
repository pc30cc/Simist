package server

import (
	"io"
	"log/slog"
	"os"
	"strings"
	"testing"

	"github.com/pc30cc/simist/services/api/internal/config"
)

func TestOpenAPIIsFresh(t *testing.T) {
	cfg := config.Config{DataKey: make([]byte, 32), SessionKey: make([]byte, 32)}
	s, err := New(cfg, nil, slog.New(slog.NewTextHandler(io.Discard, nil)))
	if err != nil {
		t.Fatal(err)
	}
	want := s.OpenAPI()
	got, err := os.ReadFile("../../openapi/openapi.yaml")
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != want {
		t.Fatal("openapi/openapi.yaml is stale: run `go run ./cmd/api openapi > openapi/openapi.yaml`")
	}
}

func TestEveryFullRouteHasPermission(t *testing.T) {
	cfg := config.Config{DataKey: make([]byte, 32), SessionKey: make([]byte, 32)}
	s, _ := New(cfg, nil, slog.New(slog.NewTextHandler(io.Discard, nil)))
	seen := map[string]bool{}
	for _, r := range s.Routes() {
		k := r.Method + " " + r.Path
		if seen[k] {
			t.Fatalf("duplicate route %s", k)
		}
		seen[k] = true
		if r.Access == Full && r.Perm == "" && r.Path != "/v1/auth/reauth" && r.Path != "/v1/auth/password" &&
			r.Path != "/v1/auth/sessions/revoke-others" && r.Path != "/v1/auth/locale" && r.Path != "/v1/auth/mfa/disable" {
			t.Fatalf("%s has no permission", k)
		}
		if r.Idempotent && r.Method == "GET" {
			t.Fatalf("%s: GET cannot be idempotent-keyed", k)
		}
	}
}

func TestEveryCustomerRouteHasSchemas(t *testing.T) {
	cfg := config.Config{DataKey: make([]byte, 32), SessionKey: make([]byte, 32)}
	s, _ := New(cfg, nil, slog.New(slog.NewTextHandler(io.Discard, nil)))
	for _, r := range s.Routes() {
		if r.Access == Customer || strings.HasPrefix(r.Path, "/v1/customer/") {
			if _, ok := customerOps[r.Method+" "+r.Path]; !ok {
				t.Fatalf("%s %s has no schema entry in openapi_customer.go", r.Method, r.Path)
			}
		}
	}
	for k := range customerOps {
		found := false
		for _, r := range s.Routes() {
			found = found || r.Method+" "+r.Path == k
		}
		if !found {
			t.Fatalf("schema entry %q has no route", k)
		}
	}
}
