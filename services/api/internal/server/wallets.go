package server

import (
	"context"
	"crypto/rand"
	"math/big"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"

	"github.com/pc30cc/simist/services/api/internal/security"
)

// Prepaid model (owner decision 2026-12-07; ADR-0012 §15): wallets for resellers and customers, packages of
// activation codes bought with a reseller wallet (on credit only up to an admin-set limit), codes redeemed by
// customers on the website, plans bought with a customer wallet on the website, and gifts. Nothing is sold in the
// apps and no money moves here: a top-up records a transfer that a person made and checked.

// ---------- wallets ----------

type walletView struct {
	ID               string `json:"id"`
	Currency         string `json:"currency"`
	BalanceMinor     int64  `json:"balance_minor"`
	CreditLimitMinor int64  `json:"credit_limit_minor"`
	AvailableMinor   int64  `json:"available_minor"` // balance + credit limit: what a reseller can still spend
}

type walletEntryView struct {
	ID           int64     `json:"id"`
	Currency     string    `json:"currency"`
	AmountMinor  int64     `json:"amount_minor"`
	BalanceAfter int64     `json:"balance_after"`
	Kind         string    `json:"kind"`
	Reference    string    `json:"reference"`
	Reason       string    `json:"reason"`
	CreatedBy    string    `json:"created_by"`
	CreatedAt    time.Time `json:"created_at"`
}

// ownerCol is one of two fixed column names, never request input.
type ownerCol string

const (
	ownerReseller ownerCol = "reseller_id"
	ownerAccount  ownerCol = "account_id"
)

// lockWallet returns the owner's wallet in a currency, creating it at zero, locked for this transaction.
func (s *Server) lockWallet(c *Ctx, col ownerCol, ownerID, currency string) (walletView, error) {
	ctx := c.Context()
	if _, err := c.Tx.Exec(ctx, `INSERT INTO wallets (`+string(col)+`, currency) VALUES ($1,$2) ON CONFLICT DO NOTHING`,
		ownerID, currency); err != nil {
		return walletView{}, err
	}
	var w walletView
	err := c.Tx.QueryRow(ctx, `SELECT id, currency, balance_minor, credit_limit_minor FROM wallets
		WHERE `+string(col)+` = $1 AND currency = $2 FOR UPDATE`, ownerID, currency).
		Scan(&w.ID, &w.Currency, &w.BalanceMinor, &w.CreditLimitMinor)
	w.AvailableMinor = w.BalanceMinor + w.CreditLimitMinor
	return w, err
}

// post changes a locked wallet's balance and appends the entry; it returns the new balance.
func (s *Server) post(c *Ctx, walletID string, amount int64, kind, reference, reason string, refID *string) (int64, error) {
	ctx := c.Context()
	var after int64
	if err := c.Tx.QueryRow(ctx, `UPDATE wallets SET balance_minor = balance_minor + $2, updated_at = $3 WHERE id = $1
		RETURNING balance_minor`, walletID, amount, s.now()).Scan(&after); err != nil {
		return 0, err
	}
	_, err := c.Tx.Exec(ctx, `INSERT INTO wallet_entries (wallet_id, amount_minor, balance_after, kind, reference, reason,
		ref_id, created_by, created_at) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`, walletID, amount, after, kind, reference,
		reason, refID, c.actorID(), s.now())
	return after, err
}

func (s *Server) wallets(c *Ctx, q querier, col ownerCol, ownerID string) ([]walletView, error) {
	return collect(c.Context(), q, `SELECT id, currency, balance_minor, credit_limit_minor FROM wallets
		WHERE `+string(col)+` = $1 ORDER BY currency`, []any{ownerID}, func(r pgx.Rows) (walletView, error) {
		var w walletView
		err := r.Scan(&w.ID, &w.Currency, &w.BalanceMinor, &w.CreditLimitMinor)
		w.AvailableMinor = w.BalanceMinor + w.CreditLimitMinor
		return w, err
	})
}

// walletOrZero: the wallet in the default currency, or a zero view when none exists yet.
func walletOrZero(ws []walletView, currency string) walletView {
	for _, w := range ws {
		if w.Currency == currency {
			return w
		}
	}
	return walletView{Currency: currency}
}

func (s *Server) walletEntries(c *Ctx, q querier, col ownerCol, ownerID string, limit, offset int) ([]walletEntryView, int, error) {
	ctx := c.Context()
	var total int
	if err := q.QueryRow(ctx, `SELECT count(*) FROM wallet_entries e JOIN wallets w ON w.id = e.wallet_id
		WHERE w.`+string(col)+` = $1`, ownerID).Scan(&total); err != nil {
		return nil, 0, err
	}
	items, err := collect(ctx, q, `SELECT e.id, w.currency, e.amount_minor, e.balance_after, e.kind, e.reference, e.reason,
		coalesce(u.display_name, ''), e.created_at
		FROM wallet_entries e JOIN wallets w ON w.id = e.wallet_id LEFT JOIN staff_users u ON u.id = e.created_by
		WHERE w.`+string(col)+` = $1 ORDER BY e.id DESC LIMIT $2 OFFSET $3`, []any{ownerID, limit, offset},
		func(r pgx.Rows) (walletEntryView, error) {
			var v walletEntryView
			return v, r.Scan(&v.ID, &v.Currency, &v.AmountMinor, &v.BalanceAfter, &v.Kind, &v.Reference, &v.Reason, &v.CreatedBy, &v.CreatedAt)
		})
	return items, total, err
}

var errInsufficient = &APIError{Status: 409, Code: "insufficient_balance", Message: "the wallet balance (and credit) is not enough"}

func validAmount(field string, v int64) error {
	if v <= 0 || v > 1_000_000_000_000_000 {
		return badRequest(field, "a positive whole amount in the currency's minor unit")
	}
	return nil
}

func refOK(field, v string, required bool) (string, error) {
	v = strings.TrimSpace(v)
	if (required && v == "") || utf8.RuneCountInString(v) > 120 || strings.ContainsAny(v, "\r\n<>") {
		return "", badRequest(field, "a reference of up to 120 characters (bank tracking number, receipt)")
	}
	return v, nil
}

// ---------- activation codes ----------

// 31 symbols without look-alikes (no 0, 1, I, L, O); 12 symbols ≈ 59 bits, shown as XXXX-XXXX-XXXX.
const codeAlphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"

func newActivationCode() string {
	b := make([]byte, 0, 14)
	n := big.NewInt(int64(len(codeAlphabet)))
	for i := 0; i < 12; i++ {
		if i > 0 && i%4 == 0 {
			b = append(b, '-')
		}
		k, err := rand.Int(rand.Reader, n)
		if err != nil {
			panic(err)
		}
		b = append(b, codeAlphabet[k.Int64()])
	}
	return string(b)
}

// normalizeCode accepts what a person types: any case, spaces or dashes, Persian/Arabic digits.
func normalizeCode(in string) string {
	var b strings.Builder
	for _, r := range strings.ToUpper(toASCIIDigits(in)) {
		if r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func toASCIIDigits(s string) string {
	return strings.Map(func(r rune) rune {
		switch {
		case r >= '۰' && r <= '۹':
			return '0' + (r - '۰')
		case r >= '٠' && r <= '٩':
			return '0' + (r - '٠')
		}
		return r
	}, s)
}

// codeHash: the lookup key of an activation code (version 2). It is an HMAC under DATA_ENCRYPTION_KEY with its own
// label, not under SESSION_SECRET, so rotating the session secret after a leak leaves sold codes working. The data
// key also seals the codes and must never change without re-sealing; if this label or key ever changes, re-hash every
// code from its sealed copy (RehashCodes shows how).
func (s *Server) codeHash(norm string) string {
	return security.MAC(s.cfg.DataKey, "activation-code-lookup-v1", norm)
}

// legacyCodeHash: version 1, under SESSION_SECRET (before review B3). Used only to re-hash old rows.
func (s *Server) legacyCodeHash(norm string) string {
	return security.MAC(s.cfg.SessionKey, "activation-code", norm)
}

// RehashCodes moves version-1 rows to version 2: open the sealed code with the old hash as associated data,
// compute the new hash, re-seal. Run at start-up after migrations; a row that cannot be opened is left and logged.
func (s *Server) RehashCodes(ctx context.Context) (int, error) {
	type row struct {
		id, hash string
		sealed   []byte
	}
	rows, err := collect(ctx, s.pool, `SELECT id, code_hash, code_sealed FROM activation_codes WHERE lookup_v = 1`, nil,
		func(r pgx.Rows) (row, error) {
			var v row
			return v, r.Scan(&v.id, &v.hash, &v.sealed)
		})
	if err != nil {
		return 0, err
	}
	n := 0
	for _, r := range rows {
		plain, err := s.box.Open(r.sealed, []byte("activation-code:"+r.hash))
		if err != nil {
			s.log.Error("activation code cannot be re-hashed (sealed copy not readable)", "code_id", r.id)
			continue
		}
		norm := normalizeCode(string(plain))
		if s.legacyCodeHash(norm) != r.hash {
			s.log.Error("activation code hash does not match its sealed copy", "code_id", r.id)
			continue
		}
		h := s.codeHash(norm)
		sealed, err := s.box.Seal(plain, []byte("activation-code:"+h))
		if err != nil {
			return n, err
		}
		if _, err := s.pool.Exec(ctx, `UPDATE activation_codes SET code_hash = $2, code_sealed = $3, lookup_v = 2
			WHERE id = $1 AND lookup_v = 1`, r.id, h, sealed); err != nil {
			return n, err
		}
		n++
	}
	return n, nil
}

// issueCodes creates an order's codes; it returns the plain codes once, for the reseller's reply.
func (s *Server) issueCodes(c *Ctx, orderID, resellerID, productID string, count int, unitPrice int64, currency string,
	validDays int) ([]string, error) {
	ctx := c.Context()
	expires := s.now().AddDate(0, 0, validDays)
	out := make([]string, 0, count)
	for i := 0; i < count; i++ {
		code := newActivationCode()
		norm := normalizeCode(code)
		h := s.codeHash(norm)
		sealed, err := s.box.Seal([]byte(code), []byte("activation-code:"+h))
		if err != nil {
			return nil, err
		}
		if _, err := c.Tx.Exec(ctx, `INSERT INTO activation_codes (order_id, reseller_id, product_id, code_hash, code_sealed,
			code_last4, unit_price_minor, currency, expires_at, created_at, lookup_v) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,2)`,
			orderID, resellerID, productID, h, sealed, norm[len(norm)-4:], unitPrice, currency, expires, s.now()); err != nil {
			return nil, err
		}
		out = append(out, code)
	}
	return out, nil
}

func (s *Server) openCode(h string, sealed []byte) string {
	p, err := s.box.Open(sealed, []byte("activation-code:"+h))
	if err != nil {
		return ""
	}
	return string(p)
}

// codeStatus: EXPIRED is derived (an unused code past its date), so nothing has to rewrite rows on a schedule.
const codeStatusSQL = `CASE WHEN ac.status = 'AVAILABLE' AND ac.expires_at <= $NOW THEN 'EXPIRED' ELSE ac.status END`

type codeView struct {
	ID          string     `json:"id"`
	Code        string     `json:"code,omitempty"` // only to the owning reseller, only while usable
	Last4       string     `json:"last4"`
	ProductSKU  string     `json:"product_sku"`
	ProductFA   string     `json:"product_name_fa"`
	ProductEN   string     `json:"product_name_en"`
	Status      string     `json:"status"`
	ExpiresAt   time.Time  `json:"expires_at"`
	CreatedAt   time.Time  `json:"created_at"`
	RedeemedAt  *time.Time `json:"redeemed_at"`
	Customer    string     `json:"customer,omitempty"` // masked email
	UnitPrice   int64      `json:"unit_price_minor"`
	Currency    string     `json:"currency"`
	OrderSource string     `json:"order_source"`
}

func (s *Server) listCodes(c *Ctx, resellerID, status string, reveal bool) (listResult[codeView], error) {
	p := c.page()
	ctx := c.Context()
	st := strings.ReplaceAll(codeStatusSQL, "$NOW", "$2")
	where := "ac.reseller_id = $1 AND $2::timestamptz IS NOT NULL"
	args := []any{resellerID, s.now()}
	if status != "" {
		switch status {
		case "AVAILABLE", "REDEEMED", "REFUNDED", "EXPIRED":
		default:
			return listResult[codeView]{}, badRequest("status", "AVAILABLE, REDEEMED, REFUNDED or EXPIRED")
		}
		where += " AND " + st + " = $3"
		args = append(args, status)
	}
	var total int
	if err := c.Q.QueryRow(ctx, `SELECT count(*) FROM activation_codes ac WHERE `+where, args...).Scan(&total); err != nil {
		return listResult[codeView]{}, err
	}
	n := len(args)
	items, err := collect(ctx, c.Q, `SELECT ac.id, ac.code_hash, ac.code_sealed, ac.code_last4, p.sku, p.name_fa, p.name_en,
		`+st+`, ac.expires_at, ac.created_at, ac.redeemed_at, coalesce(a.email, ''), ac.unit_price_minor, ac.currency, o.source
		FROM activation_codes ac JOIN products p ON p.id = ac.product_id JOIN package_orders o ON o.id = ac.order_id
		LEFT JOIN customer_accounts a ON a.id = ac.redeemed_by
		WHERE `+where+` ORDER BY ac.created_at DESC, ac.id LIMIT $`+strconv.Itoa(n+1)+` OFFSET $`+strconv.Itoa(n+2),
		append(args, p.Limit, p.Offset), func(r pgx.Rows) (codeView, error) {
			var v codeView
			var h, email string
			var sealed []byte
			err := r.Scan(&v.ID, &h, &sealed, &v.Last4, &v.ProductSKU, &v.ProductFA, &v.ProductEN, &v.Status, &v.ExpiresAt,
				&v.CreatedAt, &v.RedeemedAt, &email, &v.UnitPrice, &v.Currency, &v.OrderSource)
			if err == nil && reveal && v.Status == "AVAILABLE" {
				v.Code = s.openCode(h, sealed)
			}
			if email != "" {
				v.Customer = maskEmail(email)
			}
			return v, err
		})
	return listResult[codeView]{items, total, p.Limit, p.Offset}, err
}

type codeCounts struct {
	Available int `json:"available"`
	Redeemed  int `json:"redeemed"`
	Expired   int `json:"expired"`
	Refunded  int `json:"refunded"`
}

func (s *Server) countCodes(c *Ctx, q querier, resellerID string) (codeCounts, error) {
	var k codeCounts
	err := q.QueryRow(c.Context(), `SELECT
		count(*) FILTER (WHERE status = 'AVAILABLE' AND expires_at > $2),
		count(*) FILTER (WHERE status = 'REDEEMED'),
		count(*) FILTER (WHERE status = 'AVAILABLE' AND expires_at <= $2),
		count(*) FILTER (WHERE status = 'REFUNDED')
		FROM activation_codes WHERE reseller_id = $1`, resellerID, s.now()).
		Scan(&k.Available, &k.Redeemed, &k.Expired, &k.Refunded)
	return k, err
}

// ---------- entitlements from codes, wallet purchases and gifts ----------

// grantSQL inserts one extending grant per selected account: a new period starts when the account's current
// period of the same product ends (or now), so a code or gift never shortens or overlaps time already held.
// $1 product, $2 days (NULL = no end), $3 source, $4 reason, $5 author (NULL for website actions), $6 now.
const grantSQL = `INSERT INTO entitlement_grants (account_id, product_id, source, starts_at, ends_at, reason, created_by,
		created_at)
	SELECT a.id, $1, $3, x.st, CASE WHEN $2::int IS NULL THEN NULL ELSE x.st + make_interval(days => $2::int) END, $4, $5, $6
	FROM customer_accounts a
	CROSS JOIN LATERAL (SELECT GREATEST($6::timestamptz, coalesce(max(g.ends_at), $6::timestamptz)) AS st
		FROM entitlement_grants g WHERE g.account_id = a.id AND g.product_id = $1 AND g.ends_at > $6
		AND NOT EXISTS (SELECT 1 FROM entitlement_revocations v WHERE v.grant_id = g.id)) x
	WHERE a.status = 'ACTIVE' AND `

func (s *Server) grantOne(c *Ctx, accountID, productID string, days *int, source, reason string) (id string, starts time.Time, ends *time.Time, err error) {
	// Every extending grant locks the account first, so two at once (two codes, a code and a purchase, a gift)
	// cannot both start from the same end and lose paid time.
	if _, err = c.Tx.Exec(c.Context(), `SELECT 1 FROM customer_accounts WHERE id = $1 FOR UPDATE`, accountID); err != nil {
		return
	}
	err = c.Tx.QueryRow(c.Context(), grantSQL+`a.id = $7 RETURNING id, starts_at, ends_at`, productID, days, source,
		reason, c.actorID(), s.now(), accountID).Scan(&id, &starts, &ends)
	if err == pgx.ErrNoRows {
		err = conflict("only an active account can receive a licence")
	}
	return
}

type productInfo struct {
	ID     string
	SKU    string
	NameFA string
	NameEN string
	Days   *int
	Active bool
}

func (s *Server) product(c *Ctx, q querier, id string) (productInfo, error) {
	var p productInfo
	err := q.QueryRow(c.Context(), `SELECT id, sku, name_fa, name_en, duration_days, active FROM products WHERE id = $1`, id).
		Scan(&p.ID, &p.SKU, &p.NameFA, &p.NameEN, &p.Days, &p.Active)
	if err == pgx.ErrNoRows {
		return p, badRequest("product_id", "no such product")
	}
	return p, err
}
