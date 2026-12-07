package server

import (
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

type productView struct {
	ID           string      `json:"id"`
	SKU          string      `json:"sku"`
	NameFA       string      `json:"name_fa"`
	NameEN       string      `json:"name_en"`
	Kind         string      `json:"kind"`
	DurationDays *int        `json:"duration_days"`
	Active       bool        `json:"active"`
	UpdatedAt    time.Time   `json:"updated_at"`
	Prices       []priceView `json:"prices"`
	TrialDays    *int        `json:"trial_days"`
	TrialActive  *bool       `json:"trial_active"`
}

type priceView struct {
	ID          string    `json:"id"`
	Region      string    `json:"region"`
	Currency    string    `json:"currency"`
	AmountMinor int64     `json:"amount_minor"`
	Status      string    `json:"status"`
	UpdatedAt   time.Time `json:"updated_at"`
}

func (s *Server) listProducts(c *Ctx, q querier, where string, args ...any) ([]productView, error) {
	ps, err := collect(c.Context(), q, `SELECT p.id, p.sku, p.name_fa, p.name_en, p.kind, p.duration_days, p.active,
		p.updated_at, t.days, t.active FROM products p LEFT JOIN trial_rules t ON t.product_id = p.id
		WHERE `+strings.ReplaceAll(where, "id = ", "p.id = ")+` ORDER BY p.active DESC, p.sku`, args, func(r pgx.Rows) (productView, error) {
		var p productView
		err := r.Scan(&p.ID, &p.SKU, &p.NameFA, &p.NameEN, &p.Kind, &p.DurationDays, &p.Active, &p.UpdatedAt,
			&p.TrialDays, &p.TrialActive)
		return p, err
	})
	if err != nil {
		return nil, err
	}
	for i := range ps {
		if ps[i].Prices, err = collect(c.Context(), q, `SELECT id, region, currency, amount_minor, status, updated_at
			FROM product_prices WHERE product_id = $1 ORDER BY region, currency`, []any{ps[i].ID},
			func(r pgx.Rows) (priceView, error) {
				var p priceView
				err := r.Scan(&p.ID, &p.Region, &p.Currency, &p.AmountMinor, &p.Status, &p.UpdatedAt)
				return p, err
			}); err != nil {
			return nil, err
		}
	}
	return ps, nil
}

func (s *Server) handleListProducts(c *Ctx) error {
	items, err := s.listProducts(c, c.Q, "true")
	if err != nil {
		return err
	}
	return c.JSON(200, map[string]any{"items": items, "payment_provider_connected": false})
}

type productReq struct {
	SKU          *string `json:"sku"`
	NameFA       *string `json:"name_fa"`
	NameEN       *string `json:"name_en"`
	Kind         *string `json:"kind"`
	DurationDays *int    `json:"duration_days"`
	Active       *bool   `json:"active"`
	Reason       string  `json:"reason"`
}

func (s *Server) handleCreateProduct(c *Ctx) error {
	var in productReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if in.SKU == nil || in.NameFA == nil || in.NameEN == nil || in.Kind == nil {
		return badRequest("", "sku, name_fa, name_en and kind are required")
	}
	if *in.Kind == "lifetime" && in.DurationDays != nil || *in.Kind != "lifetime" && in.DurationDays == nil {
		return badRequest("duration_days", "a lifetime product has no duration; other kinds need one")
	}
	var id string
	err := c.Tx.QueryRow(c.Context(), `INSERT INTO products (sku, name_fa, name_en, kind, duration_days) VALUES
		($1,$2,$3,$4,$5) RETURNING id`, strings.ToLower(strings.TrimSpace(*in.SKU)), strings.TrimSpace(*in.NameFA),
		strings.TrimSpace(*in.NameEN), *in.Kind, in.DurationDays).Scan(&id)
	if err != nil {
		return err
	}
	ps, err := s.listProducts(c, c.Tx, "id = $1", id)
	if err != nil {
		return err
	}
	if err := c.Audit("catalog.product_create", "product", id, in.Reason, nil, ps[0]); err != nil {
		return err
	}
	return c.JSON(201, ps[0])
}

func (s *Server) handlePatchProduct(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in productReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	if in.SKU != nil || in.Kind != nil || in.DurationDays != nil {
		return badRequest("", "sku, kind and duration are fixed once created (sales refer to them); create a new product")
	}
	ctx := c.Context()
	before, err := s.listProducts(c, c.Tx, "id = $1", id)
	if err != nil {
		return err
	}
	if len(before) == 0 {
		return errNotFound
	}
	set := func(col string, v any) error {
		_, err := c.Tx.Exec(ctx, `UPDATE products SET `+col+` = $2, updated_at = now() WHERE id = $1`, id, v)
		return err
	}
	for col, v := range map[string]*string{"name_fa": in.NameFA, "name_en": in.NameEN} {
		if v != nil {
			if n := utf8.RuneCountInString(strings.TrimSpace(*v)); n < 1 || n > 120 {
				return badRequest(col, "1 to 120 characters")
			}
			if err := set(col, strings.TrimSpace(*v)); err != nil {
				return err
			}
		}
	}
	if in.Active != nil {
		if err := set("active", *in.Active); err != nil {
			return err
		}
	}
	after, err := s.listProducts(c, c.Tx, "id = $1", id)
	if err != nil {
		return err
	}
	if err := c.Audit("catalog.product_update", "product", id, in.Reason, before[0], after[0]); err != nil {
		return err
	}
	return c.JSON(200, after[0])
}

type priceReq struct {
	Region      string `json:"region"`
	Currency    string `json:"currency"`
	AmountMinor int64  `json:"amount_minor"`
	Reason      string `json:"reason"`
}

// handlePutPrice sets a DRAFT price for a region and currency. Draft prices are not offered to anyone: no payment
// provider is connected (D24 item 5).
func (s *Server) handlePutPrice(c *Ctx) error {
	id, err := c.pathID("id")
	if err != nil {
		return err
	}
	var in priceReq
	if err := c.Decode(&in); err != nil {
		return err
	}
	if err := reasonOK(in.Reason); err != nil {
		return err
	}
	in.Region, in.Currency = strings.ToUpper(in.Region), strings.ToUpper(in.Currency)
	if len(in.Region) != 2 || !currencyRe.MatchString(in.Currency) || in.AmountMinor < 0 || in.AmountMinor > 1_000_000_000_000 {
		return badRequest("", "region (two letters), currency IRT (toman) or USD and a non-negative amount are required")
	}
	ctx := c.Context()
	var before *int64
	c.Tx.QueryRow(ctx, `SELECT amount_minor FROM product_prices WHERE product_id = $1 AND region = $2 AND currency = $3`,
		id, in.Region, in.Currency).Scan(&before) //nolint:errcheck
	// Any change returns the price to DRAFT: an approval covers one amount only.
	if _, err := c.Tx.Exec(ctx, `INSERT INTO product_prices (product_id, region, currency, amount_minor) VALUES ($1,$2,$3,$4)
		ON CONFLICT (product_id, region, currency) DO UPDATE SET amount_minor = EXCLUDED.amount_minor, status = 'DRAFT',
		approved_by = NULL, approved_at = NULL, updated_at = now()`, id, in.Region, in.Currency, in.AmountMinor); err != nil {
		return err
	}
	if err := priceHistory(c, id, in.Region, in.Currency, in.AmountMinor, "DRAFT", in.Reason); err != nil {
		return err
	}
	if err := c.Audit("catalog.draft_price", "product", id, in.Reason,
		map[string]any{"region": in.Region, "currency": in.Currency, "amount_minor": before},
		map[string]any{"region": in.Region, "currency": in.Currency, "amount_minor": in.AmountMinor, "status": "DRAFT"}); err != nil {
		return err
	}
	ps, err := s.listProducts(c, c.Tx, "id = $1", id)
	if err != nil {
		return err
	}
	return c.JSON(200, ps[0])
}
