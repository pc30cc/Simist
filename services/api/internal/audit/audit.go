// Package audit writes the append-only, hash-chained audit log. Each entry's hash is
// SHA-256(prev_hash || canonical JSON of the entry); the table refuses UPDATE, DELETE and TRUNCATE, and Verify
// recomputes the chain so a direct database edit is detectable.
package audit

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
)

// Entry is one mutation: actor, reason, target, before/after (spec §28).
type Entry struct {
	ActorID    *string // nil for the system
	ActorRole  string
	Action     string
	TargetType string
	TargetID   string
	Reason     string
	Before     any
	After      any
	RequestID  string
	IP         string
}

const lockKey = 7_310_004_013

var genesis = make([]byte, 32)

// Canonical re-encodes v through a generic decode so that the bytes hashed at insert equal the bytes recomputed
// from the jsonb column later (sorted keys, numbers kept as written).
func Canonical(v any) ([]byte, error) {
	if v == nil {
		return []byte("null"), nil
	}
	raw, ok := v.([]byte)
	if !ok {
		var err error
		if raw, err = json.Marshal(v); err != nil {
			return nil, err
		}
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var g any
	if err := dec.Decode(&g); err != nil {
		return nil, err
	}
	return json.Marshal(g)
}

type hashed struct {
	At         string          `json:"at"`
	ActorID    string          `json:"actor_id"`
	ActorRole  string          `json:"actor_role"`
	Action     string          `json:"action"`
	TargetType string          `json:"target_type"`
	TargetID   string          `json:"target_id"`
	Reason     string          `json:"reason"`
	Before     json.RawMessage `json:"before"`
	After      json.RawMessage `json:"after"`
	RequestID  string          `json:"request_id"`
	IP         string          `json:"ip"`
}

func digest(prev []byte, h hashed) ([]byte, error) {
	b, err := json.Marshal(h)
	if err != nil {
		return nil, err
	}
	s := sha256.New()
	s.Write(prev)
	s.Write(b)
	return s.Sum(nil), nil
}

func fmtTime(t time.Time) string { return t.UTC().Format("2006-01-02T15:04:05.000000Z") }

// Write appends e inside tx. The transaction-scoped advisory lock serialises writers so the chain stays linear.
func Write(ctx context.Context, tx pgx.Tx, e Entry) error {
	if e.Reason == "" || e.Action == "" || e.TargetType == "" || e.TargetID == "" {
		return fmt.Errorf("audit entry needs action, target and reason")
	}
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock($1)`, lockKey); err != nil {
		return err
	}
	prev := genesis
	if err := tx.QueryRow(ctx, `SELECT hash FROM audit_events ORDER BY id DESC LIMIT 1`).Scan(&prev); err != nil &&
		err != pgx.ErrNoRows {
		return err
	}
	before, err := Canonical(e.Before)
	if err != nil {
		return err
	}
	after, err := Canonical(e.After)
	if err != nil {
		return err
	}
	at := time.Now().UTC().Truncate(time.Microsecond)
	actor := ""
	if e.ActorID != nil {
		actor = *e.ActorID
	}
	h, err := digest(prev, hashed{fmtTime(at), actor, e.ActorRole, e.Action, e.TargetType, e.TargetID, e.Reason,
		before, after, e.RequestID, e.IP})
	if err != nil {
		return err
	}
	_, err = tx.Exec(ctx, `INSERT INTO audit_events (at, actor_id, actor_role, action, target_type, target_id, reason,
		before, after, request_id, ip, prev_hash, hash) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)`,
		at, e.ActorID, e.ActorRole, e.Action, e.TargetType, e.TargetID, e.Reason, nullJSON(before), nullJSON(after),
		e.RequestID, e.IP, prev, h)
	return err
}

func nullJSON(b []byte) any {
	if string(b) == "null" {
		return nil
	}
	return string(b)
}

type Querier interface {
	Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error)
}

// VerifyResult reports the first broken link, if any.
type VerifyResult struct {
	Checked  int64  `json:"checked"`
	OK       bool   `json:"ok"`
	BrokenAt *int64 `json:"broken_at,omitempty"`
	Detail   string `json:"detail,omitempty"`
}

// Verify walks the whole chain in id order.
func Verify(ctx context.Context, q Querier) (VerifyResult, error) {
	rows, err := q.Query(ctx, `SELECT id, at, coalesce(actor_id::text, ''), actor_role, action, target_type, target_id,
		reason, coalesce(before::text, 'null'), coalesce(after::text, 'null'), request_id, ip, prev_hash, hash
		FROM audit_events ORDER BY id`)
	if err != nil {
		return VerifyResult{}, err
	}
	defer rows.Close()
	res := VerifyResult{OK: true}
	prev := genesis
	for rows.Next() {
		var id int64
		var at time.Time
		var h hashed
		var before, after string
		var prevHash, hash []byte
		if err := rows.Scan(&id, &at, &h.ActorID, &h.ActorRole, &h.Action, &h.TargetType, &h.TargetID, &h.Reason,
			&before, &after, &h.RequestID, &h.IP, &prevHash, &hash); err != nil {
			return res, err
		}
		res.Checked++
		h.At = fmtTime(at)
		b, err := Canonical([]byte(before))
		if err != nil {
			return res, err
		}
		a, err := Canonical([]byte(after))
		if err != nil {
			return res, err
		}
		h.Before, h.After = b, a
		want, err := digest(prev, h)
		if err != nil {
			return res, err
		}
		if !bytes.Equal(prevHash, prev) || !bytes.Equal(hash, want) {
			res.OK = false
			res.BrokenAt = &id
			res.Detail = "hash mismatch"
			return res, nil
		}
		prev = hash
	}
	return res, rows.Err()
}
