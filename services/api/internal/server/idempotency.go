package server

import (
	"bytes"
	"crypto/sha256"
	"io"
	"net/http"
)

// idempotencyBegin claims (actor, key) inside the request transaction. The same key with the same request
// replays the stored response; with a different request it is refused. Because the claim and the handler's effect
// commit together, a crash leaves either both or neither.
func (s *Server) idempotencyBegin(c *Ctx, rt Route) (replayed bool, err error) {
	key := c.R.Header.Get("Idempotency-Key")
	if len(key) < 8 || len(key) > 128 {
		return false, &APIError{Status: 428, Code: "idempotency_key_required",
			Message: "send an Idempotency-Key header (8 to 128 characters)"}
	}
	body, err := io.ReadAll(c.R.Body)
	if err != nil {
		return false, badRequest("", "could not read the body")
	}
	c.R.Body = io.NopCloser(bytes.NewReader(body))
	h := sha256.New()
	h.Write([]byte(c.R.Method + " " + c.R.URL.Path + "\x00"))
	h.Write(body)
	sum := h.Sum(nil)
	ctx := c.Context()
	tag, err := c.Tx.Exec(ctx, `INSERT INTO idempotency_keys (actor_id, key, route, request_hash) VALUES ($1,$2,$3,$4)
		ON CONFLICT DO NOTHING`, c.User.ID, key, rt.Method+" "+rt.Path, sum)
	if err != nil {
		return false, err
	}
	if tag.RowsAffected() == 1 {
		c.W.Header().Set("Idempotency-Key", key)
		c.idemKey = key
		return false, nil
	}
	var stored []byte
	var status *int
	var resp []byte
	if err := c.Tx.QueryRow(ctx, `SELECT request_hash, status_code, response FROM idempotency_keys
		WHERE actor_id = $1 AND key = $2`, c.User.ID, key).Scan(&stored, &status, &resp); err != nil {
		return false, err
	}
	if !bytes.Equal(stored, sum) {
		return false, &APIError{Status: 422, Code: "idempotency_key_reused",
			Message: "this Idempotency-Key was used for a different request"}
	}
	if status == nil {
		return false, &APIError{Status: 409, Code: "idempotency_in_progress", Message: "the same request is in progress"}
	}
	c.W.Header().Set("Idempotent-Replayed", "true")
	c.status, c.body = *status, resp
	if len(resp) == 0 {
		c.body = nil
	}
	return true, nil
}

func (s *Server) idempotencyFinish(c *Ctx) error {
	status := c.status
	if status == 0 {
		status = http.StatusNoContent
	}
	body := c.body
	if c.idemBody != nil { // a handler may keep secrets (activation codes) out of the stored replay copy
		body = c.idemBody
	}
	_, err := c.Tx.Exec(c.Context(), `UPDATE idempotency_keys SET status_code = $3, response = $4
		WHERE actor_id = $1 AND key = $2`, c.User.ID, c.idemKey, status, body)
	return err
}
