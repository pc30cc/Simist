package mail

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestResendSendAndClasses(t *testing.T) {
	var got struct {
		auth, idem string
		body       map[string]any
	}
	status, reply := 200, `{"id":"x"}`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/emails" || r.Method != http.MethodPost {
			t.Errorf("unexpected %s %s", r.Method, r.URL.Path)
		}
		got.auth, got.idem = r.Header.Get("Authorization"), r.Header.Get("Idempotency-Key")
		json.NewDecoder(r.Body).Decode(&got.body) //nolint:errcheck
		w.WriteHeader(status)
		w.Write([]byte(reply)) //nolint:errcheck
	}))
	defer srv.Close()
	r := NewResendAt(srv.URL, "re_test_key", "2Tell <no-reply@example.test>")
	msg := Message{ID: "42", To: "a@example.test", Subject: "s", Text: "t", HTML: "<p>h</p>"}
	if err := r.Send(context.Background(), msg); err != nil {
		t.Fatal(err)
	}
	if got.auth != "Bearer re_test_key" || got.idem != "outbox-42" || got.body["from"] != "2Tell <no-reply@example.test>" {
		t.Fatalf("request %+v", got)
	}
	for _, c := range []struct {
		status    int
		reply     string
		class     string
		retryable bool
	}{
		{401, `{"name":"missing_api_key","message":"Missing API key"}`, ClassAuthFailed, false},
		{403, `{"name":"invalid_api_key","message":"API key is invalid"}`, ClassAuthFailed, false},
		{403, `{"name":"validation_error","message":"The example.test domain is not verified. Please add and verify your domain"}`, ClassDomainNotVerified, false},
		{429, `{"name":"rate_limit_exceeded","message":"Too many requests"}`, ClassRateLimited, true},
		{500, `{"name":"internal_server_error","message":"x"}`, ClassUnavailable, true},
		{422, `{"name":"validation_error","message":"Invalid to field"}`, ClassInvalidRequest, false},
	} {
		status, reply = c.status, c.reply
		err := r.Send(context.Background(), msg)
		if cl, rt := Classify(err); cl != c.class || rt != c.retryable {
			t.Errorf("%d %s: got %s/%v want %s/%v", c.status, c.reply, cl, rt, c.class, c.retryable)
		}
		if err != nil && contains(err.Error(), "re_test_key") {
			t.Error("the key leaks into an error")
		}
	}
	// A provider that does not answer in time: retry later.
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { time.Sleep(300 * time.Millisecond) }))
	defer slow.Close()
	rs := NewResendAt(slow.URL, "re_test_key", "a@example.test")
	rs.client.Timeout = 50 * time.Millisecond
	if cl, rt := Classify(rs.Send(context.Background(), msg)); cl != ClassUnavailable || !rt {
		t.Fatalf("timeout: %s %v", cl, rt)
	}
	if cl, rt := Classify(Hold{}.Send(context.Background(), msg)); cl != ClassHeld || !rt {
		t.Fatalf("hold: %s %v", cl, rt)
	}
	if NewResend("k", "a@example.test").base != "https://api.resend.com" {
		t.Fatal("production base must be Resend's API host")
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
