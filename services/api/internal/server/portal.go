package server

// Reseller portal. The reseller is always the caller's own (from the session); no portal route accepts a reseller
// or account id, so one shop can never read another shop's data or any customer's private data. Since the prepaid
// model (ADR-0012 §15) the portal is the wallet, packages and activation codes (wallets_handlers.go).

func (c *Ctx) resellerID() (string, error) {
	if c.User == nil || c.User.ResellerID == nil || !c.User.Role.IsReseller() {
		return "", errForbidden
	}
	return *c.User.ResellerID, nil
}
