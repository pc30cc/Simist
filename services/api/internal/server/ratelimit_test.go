package server

import (
	"testing"
	"time"
)

func TestLimiterBurstRefillAndBackwardClock(t *testing.T) {
	l := newLimiter()
	t0 := time.Unix(1_800_000_000, 0)
	for i := 0; i < 3; i++ {
		if !l.allow("k", 3, 6, t0) {
			t.Fatalf("burst %d refused", i)
		}
	}
	if l.allow("k", 3, 6, t0) {
		t.Fatal("over burst accepted")
	}
	if !l.allow("k", 3, 6, t0.Add(10*time.Second)) { // 6/min = 1 per 10 s
		t.Fatal("refill missing")
	}
	// A clock stepping back must not drain the bucket below what it was.
	if !l.allow("j", 2, 6, t0) {
		t.Fatal("first request refused")
	}
	if !l.allow("j", 2, 6, t0.Add(-time.Hour)) {
		t.Fatal("backward clock removed tokens")
	}
	if l.allow("j", 2, 6, t0.Add(-time.Hour)) {
		t.Fatal("over burst accepted after a backward step")
	}
}
