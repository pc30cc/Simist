package security

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

func TestPasswordRoundTrip(t *testing.T) {
	h, err := HashPassword("correct horse battery staple", TestArgon2)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(h, "$argon2id$v=19$m=8192,t=1,p=1$") {
		t.Fatalf("unexpected encoding %q", h)
	}
	ok, rehash, err := VerifyPassword("correct horse battery staple", h, TestArgon2)
	if err != nil || !ok || rehash {
		t.Fatalf("verify: ok=%v rehash=%v err=%v", ok, rehash, err)
	}
	ok, _, _ = VerifyPassword("correct horse battery stapl3", h, TestArgon2)
	if ok {
		t.Fatal("wrong password accepted")
	}
	_, rehash, _ = VerifyPassword("correct horse battery staple", h, DefaultArgon2)
	if !rehash {
		t.Fatal("parameter change not detected")
	}
	h2, _ := HashPassword("correct horse battery staple", TestArgon2)
	if h == h2 {
		t.Fatal("salt not random")
	}
}

func TestPasswordRejectsMalformed(t *testing.T) {
	for _, enc := range []string{"", "$2a$10$abc", "$argon2i$v=19$m=1,t=1,p=1$AA$AA", "$argon2id$v=19$m=99999999,t=1,p=1$AA$AA"} {
		if ok, _, err := VerifyPassword("x", enc, TestArgon2); ok || err == nil {
			t.Fatalf("%q: ok=%v err=%v", enc, ok, err)
		}
	}
}

func TestPasswordPolicy(t *testing.T) {
	if CheckPasswordPolicy("short") == nil {
		t.Fatal("short password accepted")
	}
	if CheckPasswordPolicy("گذرواژهٔ‌بلند‌فارسی") != nil {
		t.Fatal("long Persian password refused")
	}
	if CheckPasswordPolicy(strings.Repeat("a", 129)) == nil {
		t.Fatal("overlong password accepted")
	}
}

func TestTOTPReplayAndWindow(t *testing.T) {
	secret, uri, err := NewTOTPSecret("Example Panel", "synthetic@example.test")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(uri, "otpauth://totp/") {
		t.Fatalf("uri %q", uri)
	}
	now := time.Unix(1_800_000_000, 0)
	code := TOTPCodeAt(secret, now)
	step, ok := VerifyTOTP(secret, code, now, 0)
	if !ok {
		t.Fatal("valid code refused")
	}
	if _, ok := VerifyTOTP(secret, code, now, step); ok {
		t.Fatal("replayed code accepted")
	}
	if _, ok := VerifyTOTP(secret, code, now.Add(30*time.Second), 0); !ok {
		t.Fatal("previous step refused within skew")
	}
	if _, ok := VerifyTOTP(secret, code, now.Add(5*time.Minute), 0); ok {
		t.Fatal("stale code accepted")
	}
	if _, ok := VerifyTOTP(secret, "12345", now, 0); ok {
		t.Fatal("short code accepted")
	}
}

func TestBox(t *testing.T) {
	k := bytes.Repeat([]byte{7}, 32)
	b, err := NewBox(k)
	if err != nil {
		t.Fatal(err)
	}
	s, err := b.Seal([]byte("secret"), []byte("row-1"))
	if err != nil {
		t.Fatal(err)
	}
	p, err := b.Open(s, []byte("row-1"))
	if err != nil || string(p) != "secret" {
		t.Fatalf("open: %q %v", p, err)
	}
	if _, err := b.Open(s, []byte("row-2")); err == nil {
		t.Fatal("value moved to another row was opened")
	}
	s[len(s)-1] ^= 1
	if _, err := b.Open(s, []byte("row-1")); err == nil {
		t.Fatal("tampered value opened")
	}
}

func TestRecoveryCode(t *testing.T) {
	c := RecoveryCode()
	if len(c) != 14 || c[4] != '-' || c[9] != '-' {
		t.Fatalf("format %q", c)
	}
	if NormalizeRecoveryCode(" "+strings.ToLower(c)+" ") != strings.ReplaceAll(c, "-", "") {
		t.Fatal("normalize")
	}
	if RecoveryCode() == c {
		t.Fatal("not random")
	}
}

func TestMAC(t *testing.T) {
	k := []byte("k")
	if MAC(k, "a", "bc") == MAC(k, "ab", "c") {
		t.Fatal("MAC parts are ambiguous")
	}
	if !EqualMAC(MAC(k, "x"), MAC(k, "x")) {
		t.Fatal("equal")
	}
}

// Review N5: a full Argon2 queue gives ErrBusy within ArgonWait or when the context ends, instead of waiting forever
// inside the request's database transaction.
func TestArgonWaitIsBounded(t *testing.T) {
	for i := 0; i < cap(argonSlots); i++ {
		argonSlots <- struct{}{}
	}
	defer func() {
		for i := 0; i < cap(argonSlots); i++ {
			<-argonSlots
		}
	}()
	old := ArgonWait
	ArgonWait = 100 * time.Millisecond
	defer func() { ArgonWait = old }()
	done := make(chan error, 2)
	go func() { _, err := HashPasswordCtx(context.Background(), "x", TestArgon2); done <- err }()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	go func() {
		_, _, err := VerifyPasswordCtx(ctx, "x", "$argon2id$v=19$m=8,t=1,p=1$c2FsdHNhbHQ$aGFzaGhhc2g", TestArgon2)
		done <- err
	}()
	for i := 0; i < 2; i++ {
		select {
		case err := <-done:
			if !errors.Is(err, ErrBusy) {
				t.Fatalf("got %v, want ErrBusy", err)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("still waiting for an Argon2 slot")
		}
	}
}
