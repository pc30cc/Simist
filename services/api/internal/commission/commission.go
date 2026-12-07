// Package commission holds the pure rules of the reseller commission ledger (spec §28): states, allowed
// transitions, and integer amounts. No floating point touches money.
package commission

import "fmt"

type State string

const (
	Pending  State = "PENDING"  // recorded; inside the hold (refund) period
	Eligible State = "ELIGIBLE" // hold period over; awaits finance approval
	Approved State = "APPROVED" // approved by finance; can be requested in a payout
	Payable  State = "PAYABLE"  // part of an approved payout request; awaits the manual transfer
	Paid     State = "PAID"     // finance recorded the manual transfer
	Reversed State = "REVERSED" // cancelled before payment (refund, error)
)

var transitions = map[State][]State{
	Pending:  {Eligible, Reversed},
	Eligible: {Approved, Reversed},
	Approved: {Payable, Reversed},
	Payable:  {Paid, Approved}, // back to Approved when a payout request is rejected
	Paid:     {},               // final: a later refund adds a negative adjustment entry instead
	Reversed: {},
}

func CanTransition(from, to State) bool {
	for _, s := range transitions[from] {
		if s == to {
			return true
		}
	}
	return false
}

func Valid(s State) bool { _, ok := transitions[s]; return ok }

// Amount = floor(base * rate_bps / 10000) for base >= 0. Rounding down never pays more than the agreed rate.
func Amount(baseMinor int64, rateBps int) (int64, error) {
	if baseMinor < 0 || rateBps < 0 || rateBps > 10000 {
		return 0, fmt.Errorf("invalid base %d or rate %d", baseMinor, rateBps)
	}
	if baseMinor > (1<<62)/10000 {
		return 0, fmt.Errorf("base too large")
	}
	return baseMinor * int64(rateBps) / 10000, nil
}

// RefundAdjustment returns the (non-positive) adjustment for a refund of refundMinor against a sale whose
// commission was saleCommission on purchaseMinor. Rounded towards zero, and never past the sale's commission once
// earlier refunds (alreadyAdjusted, non-positive) are counted.
func RefundAdjustment(saleCommission, purchaseMinor, refundMinor, alreadyAdjusted int64) (int64, error) {
	if purchaseMinor <= 0 || refundMinor <= 0 || saleCommission < 0 || alreadyAdjusted > 0 {
		return 0, fmt.Errorf("invalid refund inputs")
	}
	if refundMinor > purchaseMinor {
		return 0, fmt.Errorf("refund exceeds purchase")
	}
	adj := -(saleCommission * refundMinor / purchaseMinor)
	if remaining := saleCommission + alreadyAdjusted; -adj > remaining {
		adj = -remaining
	}
	return adj, nil
}
