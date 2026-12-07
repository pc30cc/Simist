package commission

import "testing"

func TestTransitions(t *testing.T) {
	ok := [][2]State{{Pending, Eligible}, {Eligible, Approved}, {Approved, Payable}, {Payable, Paid},
		{Pending, Reversed}, {Eligible, Reversed}, {Approved, Reversed}, {Payable, Approved}}
	for _, p := range ok {
		if !CanTransition(p[0], p[1]) {
			t.Fatalf("%s->%s refused", p[0], p[1])
		}
	}
	bad := [][2]State{{Paid, Reversed}, {Paid, Approved}, {Reversed, Pending}, {Pending, Paid}, {Pending, Approved},
		{Eligible, Paid}, {Approved, Paid}, {Payable, Reversed}}
	for _, p := range bad {
		if CanTransition(p[0], p[1]) {
			t.Fatalf("%s->%s allowed", p[0], p[1])
		}
	}
}

func TestAmount(t *testing.T) {
	cases := []struct {
		base int64
		bps  int
		want int64
	}{{1_000_000, 2000, 200_000}, {999, 1500, 149}, {0, 5000, 0}, {123, 0, 0}, {7, 10000, 7}}
	for _, c := range cases {
		got, err := Amount(c.base, c.bps)
		if err != nil || got != c.want {
			t.Fatalf("Amount(%d,%d)=%d,%v want %d", c.base, c.bps, got, err, c.want)
		}
	}
	for _, c := range [][2]int64{{-1, 100}, {1, -1}, {1, 10001}} {
		if _, err := Amount(c[0], int(c[1])); err == nil {
			t.Fatalf("accepted %v", c)
		}
	}
}

func TestRefundAdjustment(t *testing.T) {
	adj, err := RefundAdjustment(200, 1000, 500, 0)
	if err != nil || adj != -100 {
		t.Fatalf("half refund: %d %v", adj, err)
	}
	adj, _ = RefundAdjustment(200, 1000, 1000, -100)
	if adj != -100 {
		t.Fatalf("capped at remaining: %d", adj)
	}
	adj, _ = RefundAdjustment(199, 1000, 333, 0)
	if adj != -66 {
		t.Fatalf("rounds toward zero: %d", adj)
	}
	if _, err := RefundAdjustment(200, 1000, 1001, 0); err == nil {
		t.Fatal("over-refund accepted")
	}
}
