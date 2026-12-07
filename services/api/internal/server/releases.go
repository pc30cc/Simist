package server

import (
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

type releaseView struct {
	ID        string    `json:"id"`
	Kind      string    `json:"kind"`
	Version   string    `json:"version"`
	MinOS     string    `json:"min_os"`
	Status    string    `json:"status"`
	NotesFA   string    `json:"notes_fa"`
	NotesEN   string    `json:"notes_en"`
	CreatedBy string    `json:"created_by"`
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
}

func (s *Server) listReleases(c *Ctx, q querier, where string, args ...any) ([]releaseView, error) {
	return collect(c.Context(), q, `SELECT r.id, r.kind, r.version, r.min_os, r.status, r.notes_fa, r.notes_en,
		u.display_name, r.created_at, r.updated_at FROM releases r JOIN staff_users u ON u.id = r.created_by
		WHERE `+where+` ORDER BY r.created_at DESC LIMIT 200`, args, func(r pgx.Rows) (releaseView, error) {
		var v releaseView
		return v, r.Scan(&v.ID, &v.Kind, &v.Version, &v.MinOS, &v.Status, &v.NotesFA, &v.NotesEN, &v.CreatedBy,
			&v.CreatedAt, &v.UpdatedAt)
	})
}

func (s *Server) handleListReleases(c *Ctx) error {
	where, args := "true", []any{}
	if k := c.R.URL.Query().Get("kind"); k != "" {
		where, args = "r.kind = $1", []any{k}
	}
	items, err := s.listReleases(c, c.Q, where, args...)
	if err != nil {
		return err
	}
	// Version adoption from sanitized pair facts (no per-device tracking).
	adoption, err := collect(c.Context(), c.Q, `SELECT 'app_android', gateway_app_version, count(*) FROM device_pairs
		WHERE released_at IS NULL GROUP BY 2 UNION ALL SELECT 'app_ios', companion_app_version, count(*) FROM device_pairs
		WHERE released_at IS NULL GROUP BY 2 ORDER BY 1, 2`, nil, func(r pgx.Rows) (map[string]any, error) {
		var k, v string
		var n int
		err := r.Scan(&k, &v, &n)
		return map[string]any{"kind": k, "version": v, "pairs": n}, err
	})
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items, "adoption": adoption, "signing_configured": false})
}

type releaseReq struct {
	Kind    string `json:"kind"`
	Version string `json:"version"`
	MinOS   string `json:"min_os"`
	NotesFA string `json:"notes_fa"`
	NotesEN string `json:"notes_en"`
	Reason  string `json:"reason"`
}

func (s *Server) handleCreateRelease(c *Ctx) error {
	var in releaseReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	var id string
	if err := c.Tx.QueryRow(c.Context(), `INSERT INTO releases (kind, version, min_os, notes_fa, notes_en, created_by)
		VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`, in.Kind, strings.TrimSpace(in.Version), strings.TrimSpace(in.MinOS),
		strings.TrimSpace(in.NotesFA), strings.TrimSpace(in.NotesEN), c.User.ID).Scan(&id); err != nil {
		return err
	}
	items, err := s.listReleases(c, c.Tx, "r.id = $1", id)
	if err != nil {
		return err
	}
	if err := c.Audit("release.create", "release", id, in.Reason, nil, items[0]); err != nil {
		return err
	}
	return c.JSON(201, items[0])
}

var releaseFlow = map[string][]string{
	"DRAFT":     {"APPROVED", "WITHDRAWN"},
	"APPROVED":  {"PUBLISHED", "DRAFT", "WITHDRAWN"},
	"PUBLISHED": {"WITHDRAWN"},
	"WITHDRAWN": {},
}

// handleReleaseStatus moves a release record. "PUBLISHED" here records the decision only: this panel does not
// upload to a store or sign anything (no signing key is configured).
func (s *Server) handleReleaseStatus(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		Status string `json:"status"`
		Reason string `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	ctx := c.Context()
	var cur string
	if err := c.Tx.QueryRow(ctx, `SELECT status FROM releases WHERE id = $1 FOR UPDATE`, id).Scan(&cur); err != nil {
		return err
	}
	ok := false
	for _, n := range releaseFlow[cur] {
		ok = ok || n == in.Status
	}
	if !ok {
		return conflict("a " + cur + " release cannot become " + in.Status)
	}
	if _, err := c.Tx.Exec(ctx, `UPDATE releases SET status = $2, updated_at = now() WHERE id = $1`, id, in.Status); err != nil {
		return err
	}
	items, err := s.listReleases(c, c.Tx, "r.id = $1", id)
	if err != nil {
		return err
	}
	if err := c.Audit("release.status", "release", id, in.Reason, map[string]string{"status": cur},
		map[string]string{"status": in.Status}); err != nil {
		return err
	}
	return c.JSON(200, items[0])
}
