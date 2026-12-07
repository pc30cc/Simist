package server

import (
	"encoding/json"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/diag"
)

type caseView struct {
	ID          string    `json:"id"`
	Number      int64     `json:"number"`
	AccountID   *string   `json:"account_id"`
	AccountMail *string   `json:"account_email"`
	Subject     string    `json:"subject"`
	Category    string    `json:"category"`
	Status      string    `json:"status"`
	Priority    string    `json:"priority"`
	AssignedTo  *string   `json:"assigned_to"`
	Assignee    *string   `json:"assignee_name"`
	CreatedAt   time.Time `json:"created_at"`
	UpdatedAt   time.Time `json:"updated_at"`
}

const caseCols = `c.id, c.number, c.account_id, a.email, c.subject, c.category, c.status, c.priority, c.assigned_to,
	u.display_name, c.created_at, c.updated_at FROM support_cases c LEFT JOIN customer_accounts a ON a.id = c.account_id
	LEFT JOIN staff_users u ON u.id = c.assigned_to`

func scanCase(r pgx.Rows) (caseView, error) {
	var v caseView
	err := r.Scan(&v.ID, &v.Number, &v.AccountID, &v.AccountMail, &v.Subject, &v.Category, &v.Status, &v.Priority,
		&v.AssignedTo, &v.Assignee, &v.CreatedAt, &v.UpdatedAt)
	return v, err
}

func (s *Server) getCase(c *Ctx, q querier, id string) (caseView, error) {
	items, err := collect(c.Context(), q, `SELECT `+caseCols+` WHERE c.id = $1`, []any{id}, scanCase)
	if err != nil {
		return caseView{}, err
	}
	if len(items) == 0 {
		return caseView{}, errNotFound
	}
	return items[0], nil
}

func (s *Server) handleListCases(c *Ctx) error {
	p := c.page()
	where, args := []string{"true"}, []any{}
	if st := c.R.URL.Query().Get("status"); st != "" {
		args = append(args, st)
		where = append(where, "c.status = $"+itoa(len(args)))
	}
	if p.Q != "" {
		args = append(args, likePattern(p.Q))
		where = append(where, "lower(c.subject) LIKE $"+itoa(len(args)))
	}
	if acc := c.R.URL.Query().Get("account_id"); acc != "" {
		if !isUUID(acc) {
			return badRequest("account_id", "invalid id")
		}
		args = append(args, acc)
		where = append(where, "c.account_id = $"+itoa(len(args)))
	}
	w := strings.Join(where, " AND ")
	var total int
	if err := c.Q.QueryRow(c.Context(), `SELECT count(*) FROM support_cases c WHERE `+w, args...).Scan(&total); err != nil {
		return err
	}
	args = append(args, p.Limit, p.Offset)
	items, err := collect(c.Context(), c.Q, `SELECT `+caseCols+` WHERE `+w+` ORDER BY c.updated_at DESC LIMIT $`+
		itoa(len(args)-1)+` OFFSET $`+itoa(len(args)), args, scanCase)
	if err != nil {
		return err
	}
	return c.JSON(200, listResult[caseView]{items, total, p.Limit, p.Offset})
}

type createCaseReq struct {
	AccountID *string `json:"account_id"`
	Subject   string  `json:"subject"`
	Category  string  `json:"category"`
	Priority  string  `json:"priority"`
	Note      string  `json:"note"`
}

func (s *Server) handleCreateCase(c *Ctx) error {
	var in createCaseReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if in.AccountID != nil && !isUUID(*in.AccountID) {
		return badRequest("account_id", "invalid id")
	}
	if in.Priority == "" {
		in.Priority = "normal"
	}
	if n := trimmedLen(in.Subject); n < 3 || n > 200 {
		return badRequest("subject", "3 to 200 characters")
	}
	ctx := c.Context()
	var id string
	if err := c.Tx.QueryRow(ctx, `INSERT INTO support_cases (account_id, subject, category, priority, created_by)
		VALUES ($1,$2,$3,$4,$5) RETURNING id`, in.AccountID, strings.TrimSpace(in.Subject), in.Category, in.Priority,
		c.User.ID).Scan(&id); err != nil {
		return err
	}
	if strings.TrimSpace(in.Note) != "" {
		if err := s.addNote(c, id, in.Note); err != nil {
			return err
		}
	}
	v, err := s.getCase(c, c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit("support.case_create", "support_case", id, "case opened", nil, v); err != nil {
		return err
	}
	return c.JSON(201, v)
}

func (s *Server) addNote(c *Ctx, caseID, body string) error {
	body = strings.TrimSpace(body)
	if n := len([]rune(body)); n < 1 || n > 4000 {
		return badRequest("body", "1 to 4000 characters")
	}
	_, err := c.Tx.Exec(c.Context(), `INSERT INTO support_notes (case_id, author_id, body) VALUES ($1,$2,$3)`, caseID, c.User.ID, body)
	if err != nil {
		return err
	}
	_, err = c.Tx.Exec(c.Context(), `UPDATE support_cases SET updated_at = now() WHERE id = $1`, caseID)
	return err
}

type noteView struct {
	ID        string    `json:"id"`
	Author    string    `json:"author"`
	Body      string    `json:"body"`
	CreatedAt time.Time `json:"created_at"`
}

type diagView struct {
	ID         string         `json:"id"`
	Data       map[string]any `json:"data"`
	ReviewedBy string         `json:"reviewed_by"`
	CreatedAt  time.Time      `json:"created_at"`
}

func (s *Server) handleGetCase(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	v, err := s.getCase(c, c.Q, id)
	if err != nil {
		return err
	}
	notes, err := collect(c.Context(), c.Q, `SELECT n.id, u.display_name, n.body, n.created_at FROM support_notes n
		JOIN staff_users u ON u.id = n.author_id WHERE n.case_id = $1 ORDER BY n.created_at`, []any{id},
		func(r pgx.Rows) (noteView, error) {
			var n noteView
			return n, r.Scan(&n.ID, &n.Author, &n.Body, &n.CreatedAt)
		})
	if err != nil {
		return err
	}
	diags, err := collect(c.Context(), c.Q, `SELECT d.id, d.data, u.display_name, d.created_at FROM support_diagnostics d
		JOIN staff_users u ON u.id = d.reviewed_by WHERE d.case_id = $1 ORDER BY d.created_at`, []any{id},
		func(r pgx.Rows) (diagView, error) {
			var d diagView
			return d, r.Scan(&d.ID, &d.Data, &d.ReviewedBy, &d.CreatedAt)
		})
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"case": v, "notes": notes, "diagnostics": diags,
		"diagnostic_keys": diag.AllowedKeys()})
}

func (s *Server) handleAddNote(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		Body string `json:"body"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if _, err := s.getCase(c, c.Tx, id); err != nil {
		return err
	}
	if err := s.addNote(c, id, in.Body); err != nil {
		return err
	}
	return c.JSON(201, map[string]string{"result": "added"})
}

type patchCaseReq struct {
	Status     *string `json:"status"`
	Priority   *string `json:"priority"`
	Category   *string `json:"category"`
	AssignedTo *string `json:"assigned_to"`
	Reason     string  `json:"reason"`
}

func (s *Server) handlePatchCase(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in patchCaseReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	ctx := c.Context()
	before, err := s.getCase(c, c.Tx, id)
	if err != nil {
		return err
	}
	for col, v := range map[string]*string{"status": in.Status, "priority": in.Priority, "category": in.Category} {
		if v != nil {
			if _, err := c.Tx.Exec(ctx, `UPDATE support_cases SET `+col+` = $2, updated_at = now() WHERE id = $1`, id, *v); err != nil {
				return err
			}
		}
	}
	if in.AssignedTo != nil {
		var assignee any
		if *in.AssignedTo != "" {
			if !isUUID(*in.AssignedTo) {
				return badRequest("assigned_to", "invalid id")
			}
			var role string
			if err := c.Tx.QueryRow(ctx, `SELECT role FROM staff_users WHERE id = $1 AND status = 'ACTIVE'`, *in.AssignedTo).Scan(&role); err != nil {
				return badRequest("assigned_to", "no active user with this id")
			}
			if role != "support_license_limited" && role != "super_admin" {
				return badRequest("assigned_to", "cases go to support_license_limited or super_admin users")
			}
			assignee = *in.AssignedTo
		}
		if _, err := c.Tx.Exec(ctx, `UPDATE support_cases SET assigned_to = $2, updated_at = now() WHERE id = $1`, id, assignee); err != nil {
			return err
		}
	}
	after, err := s.getCase(c, c.Tx, id)
	if err != nil {
		return err
	}
	if err := c.Audit("support.case_update", "support_case", id, in.Reason, before, after); err != nil {
		return err
	}
	return c.JSON(200, after)
}

// handleAddDiagnostics stores a reviewed, allowlisted diagnostics summary (see internal/diag).
func (s *Server) handleAddDiagnostics(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in struct {
		Data   map[string]json.RawMessage `json:"data"`
		Reason string                     `json:"reason"`
	}
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	clean, err := diag.Validate(in.Data)
	if err != nil {
		return badRequest("data", err.Error())
	}
	if _, err := s.getCase(c, c.Tx, id); err != nil {
		return err
	}
	b, _ := json.Marshal(clean)
	var did string
	if err := c.Tx.QueryRow(c.Context(), `INSERT INTO support_diagnostics (case_id, data, reviewed_by) VALUES ($1,$2,$3)
		RETURNING id`, id, b, c.User.ID).Scan(&did); err != nil {
		return err
	}
	if err := c.Audit("support.diagnostics_added", "support_case", id, in.Reason, nil, clean); err != nil {
		return err
	}
	return c.JSON(201, map[string]any{"id": did, "data": clean})
}
