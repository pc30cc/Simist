// Package security holds the API's use of reviewed primitives: argon2id (golang.org/x/crypto), TOTP (RFC 6238 via
// github.com/pquerna/otp), AES-256-GCM and HMAC-SHA-256 from the Go standard library. Nothing here is a custom
// cryptographic construction.
package security

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/crypto/argon2"
)

// Argon2id parameters: OWASP Password Storage Cheat Sheet (m=19 MiB, t=2, p=1 minimum); we use m=64 MiB, t=3, p=2.
type Argon2Params struct {
	Memory  uint32 // KiB
	Time    uint32
	Threads uint8
	KeyLen  uint32
	SaltLen uint32
}

var DefaultArgon2 = Argon2Params{Memory: 64 * 1024, Time: 3, Threads: 2, KeyLen: 32, SaltLen: 16}

// TestArgon2 is cheaper, used only by tests.
var TestArgon2 = Argon2Params{Memory: 8 * 1024, Time: 1, Threads: 1, KeyLen: 32, SaltLen: 16}

var ErrPasswordPolicy = errors.New("password must be 12 to 128 characters")

// CheckPasswordPolicy follows NIST SP 800-63B: length over composition rules; any characters allowed.
func CheckPasswordPolicy(pw string) error {
	n := utf8.RuneCountInString(pw)
	if n < 12 || n > 128 {
		return ErrPasswordPolicy
	}
	return nil
}

// argonSlots bounds concurrent Argon2 work: each takes Memory KiB (64 MiB by default), so without a bound a burst of
// sign-ins could exceed the API container's memory limit (512 MiB) and get it killed. Four at once is 256 MiB; the
// rest wait their turn, but at most ArgonWait and never past the request's context: the wait happens inside the
// request's database transaction, so an unbounded queue would hold every pool connection.
var argonSlots = make(chan struct{}, 4)

// ArgonWait is the longest a caller waits for a free slot before getting ErrBusy.
var ArgonWait = 2 * time.Second

// HoldAllArgonSlotsForTest takes every Argon2 slot until release is called, so tests can see the busy answer.
func HoldAllArgonSlotsForTest() (release func()) {
	for i := 0; i < cap(argonSlots); i++ {
		argonSlots <- struct{}{}
	}
	return func() {
		for i := 0; i < cap(argonSlots); i++ {
			<-argonSlots
		}
	}
}

// ErrBusy means no Argon2 slot became free in time; callers answer 503 and the client tries again.
var ErrBusy = errors.New("password hashing busy")

func idKey(ctx context.Context, pw, salt []byte, p Argon2Params) ([]byte, error) {
	t := time.NewTimer(ArgonWait)
	defer t.Stop()
	select {
	case argonSlots <- struct{}{}:
	case <-ctx.Done():
		return nil, ErrBusy
	case <-t.C:
		return nil, ErrBusy
	}
	defer func() { <-argonSlots }()
	return argon2.IDKey(pw, salt, p.Time, p.Memory, p.Threads, p.KeyLen), nil
}

// HashPassword returns a PHC-format string: $argon2id$v=19$m=..,t=..,p=..$salt$hash
func HashPassword(pw string, p Argon2Params) (string, error) {
	return HashPasswordCtx(context.Background(), pw, p)
}

// HashPasswordCtx is HashPassword that gives up with ErrBusy when ctx ends or no Argon2 slot is free in time.
func HashPasswordCtx(ctx context.Context, pw string, p Argon2Params) (string, error) {
	salt := make([]byte, p.SaltLen)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	h, err := idKey(ctx, []byte(pw), salt, p)
	if err != nil {
		return "", err
	}
	b64 := base64.RawStdEncoding
	return fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=%d$%s$%s", argon2.Version, p.Memory, p.Time, p.Threads,
		b64.EncodeToString(salt), b64.EncodeToString(h)), nil
}

// VerifyPassword compares in constant time. needsRehash is true when the stored parameters differ from want.
func VerifyPassword(pw, encoded string, want Argon2Params) (ok bool, needsRehash bool, err error) {
	return VerifyPasswordCtx(context.Background(), pw, encoded, want)
}

// VerifyPasswordCtx is VerifyPassword that gives up with ErrBusy when ctx ends or no Argon2 slot is free in time.
func VerifyPasswordCtx(ctx context.Context, pw, encoded string, want Argon2Params) (ok bool, needsRehash bool, err error) {
	parts := strings.Split(encoded, "$")
	if len(parts) != 6 || parts[1] != "argon2id" {
		return false, false, errors.New("unsupported password hash")
	}
	var v int
	if _, err := fmt.Sscanf(parts[2], "v=%d", &v); err != nil || v != argon2.Version {
		return false, false, errors.New("unsupported argon2 version")
	}
	var p Argon2Params
	if _, err := fmt.Sscanf(parts[3], "m=%d,t=%d,p=%d", &p.Memory, &p.Time, &p.Threads); err != nil {
		return false, false, errors.New("bad argon2 parameters")
	}
	if p.Memory > 1<<21 || p.Time > 20 || p.Threads == 0 {
		return false, false, errors.New("argon2 parameters out of range")
	}
	b64 := base64.RawStdEncoding
	salt, err := b64.DecodeString(parts[4])
	if err != nil {
		return false, false, err
	}
	sum, err := b64.DecodeString(parts[5])
	if err != nil || len(sum) == 0 || len(sum) > 64 {
		return false, false, errors.New("bad argon2 hash")
	}
	p.KeyLen = uint32(len(sum))
	got, err := idKey(ctx, []byte(pw), salt, p)
	if err != nil {
		return false, false, err
	}
	ok = subtle.ConstantTimeCompare(got, sum) == 1
	needsRehash = p.Memory != want.Memory || p.Time != want.Time || p.Threads != want.Threads ||
		uint32(len(sum)) != want.KeyLen
	return ok, needsRehash, nil
}
