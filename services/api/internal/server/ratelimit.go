package server

import (
	"sync"
	"time"
)

// limiter is an in-memory token bucket per key. It protects one API instance; the per-account lockout in the
// database works across instances.
type limiter struct {
	mu      sync.Mutex
	buckets map[string]*bucket
}

type bucket struct {
	tokens float64
	last   time.Time
}

func newLimiter() *limiter { return &limiter{buckets: map[string]*bucket{}} }

// allow takes one token from key's bucket of size burst refilled at perMinute tokens per minute.
func (l *limiter) allow(key string, burst int, perMinute float64, now time.Time) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if len(l.buckets) > 50000 {
		for k, b := range l.buckets {
			if now.Sub(b.last) > 10*time.Minute {
				delete(l.buckets, k)
			}
		}
	}
	b, ok := l.buckets[key]
	if !ok {
		b = &bucket{tokens: float64(burst), last: now}
		l.buckets[key] = b
	}
	if el := now.Sub(b.last); el > 0 { // a clock that steps backwards never removes tokens
		b.tokens += el.Minutes() * perMinute
	}
	if b.tokens > float64(burst) {
		b.tokens = float64(burst)
	}
	b.last = now
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}

var errRateLimited = &APIError{Status: 429, Code: "rate_limited", Message: "too many attempts; wait a minute"}
