package server

import (
	"context"
	"errors"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"

	"github.com/pc30cc/simist/services/api/internal/audit"
)

// mapDBError turns constraint violations into typed client errors; everything else stays a 500.
func mapDBError(err error) *APIError {
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound
	}
	var pe *pgconn.PgError
	if !errors.As(err, &pe) {
		return nil
	}
	switch pe.Code {
	case "23505":
		return conflict("a record with the same unique value already exists")
	case "23514", "22P02", "22001", "23502":
		return badRequest(pe.ColumnName, "a value is outside its allowed form")
	case "23503":
		return badRequest(pe.ColumnName, "a referenced record does not exist")
	case "42501":
		return &APIError{Status: 409, Code: "immutable", Message: "this record is append-only"}
	case "57014":
		return &APIError{Status: 503, Code: "timeout", Message: "the database took too long"}
	}
	return nil
}

// Audit appends an audit entry in the request transaction.
func (c *Ctx) Audit(action, targetType, targetID, reason string, before, after any) error {
	role := "system"
	actor := c.actorID()
	if c.User != nil {
		role = string(c.User.Role)
	} else if c.Cust != nil {
		role, actor = "customer", nil // customers are not staff; their id is the target
	}
	return audit.Write(c.Context(), c.Tx, audit.Entry{
		ActorID: actor, ActorRole: role, Action: action, TargetType: targetType, TargetID: targetID,
		Reason: reason, Before: before, After: after, RequestID: c.RequestID, IP: c.IP,
	})
}

// ---- query helpers ----

type page struct {
	Limit  int
	Offset int
	Q      string
}

func (c *Ctx) page() page {
	p := page{Limit: 25}
	v := c.R.URL.Query()
	if n, err := strconv.Atoi(v.Get("limit")); err == nil && n >= 1 && n <= 100 {
		p.Limit = n
	}
	if n, err := strconv.Atoi(v.Get("offset")); err == nil && n >= 0 && n <= 100000 {
		p.Offset = n
	}
	p.Q = strings.TrimSpace(v.Get("q"))
	if len(p.Q) > 100 {
		p.Q = p.Q[:100]
	}
	return p
}

// likePattern escapes LIKE wildcards in user input.
func likePattern(q string) string {
	r := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)
	return "%" + r.Replace(strings.ToLower(q)) + "%"
}

type listResult[T any] struct {
	Items  []T `json:"items"`
	Total  int `json:"total"`
	Limit  int `json:"limit"`
	Offset int `json:"offset"`
}

func collect[T any](ctx context.Context, q querier, sql string, args []any, scan func(pgx.Rows) (T, error)) ([]T, error) {
	rows, err := q.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []T{}
	for rows.Next() {
		v, err := scan(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, rows.Err()
}

func (c *Ctx) pathID(name string) (string, error) {
	v := c.R.PathValue(name)
	if !isUUID(v) {
		return "", errNotFound
	}
	return v, nil
}

func isUUID(s string) bool {
	if len(s) != 36 {
		return false
	}
	for i, ch := range s {
		switch i {
		case 8, 13, 18, 23:
			if ch != '-' {
				return false
			}
		default:
			if !(ch >= '0' && ch <= '9' || ch >= 'a' && ch <= 'f' || ch >= 'A' && ch <= 'F') {
				return false
			}
		}
	}
	return true
}

// reason validates the mandatory reason of a mutation.
func reasonOK(r string) error {
	n := len([]rune(strings.TrimSpace(r)))
	if n < 3 || n > 500 {
		return badRequest("reason", "a reason of 3 to 500 characters is required")
	}
	return nil
}
