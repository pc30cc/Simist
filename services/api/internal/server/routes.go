package server

import (
	"net/http"

	"github.com/pc30cc/simist/services/api/internal/authz"
)

// buildRoutes is the API's single route table. Every non-public route names its permission; Reauth marks
// sensitive changes (recent password + code); Idempotent marks financial and entitlement mutations.
func (s *Server) buildRoutes() []Route {
	G, P, PA, D := http.MethodGet, http.MethodPost, http.MethodPatch, http.MethodPut
	return []Route{
		// health and public
		{Method: G, Path: "/health/live", Access: Public, Summary: "liveness", Handle: s.handleLive},
		{Method: G, Path: "/health/ready", Access: Public, Summary: "readiness (database reachable)", Handle: s.handleReady},
		{Method: G, Path: "/v1/public/branding", Access: Public, Summary: "app name and public domain", Handle: s.handlePublicBranding},
		{Method: G, Path: "/v1/public/referrals/{code}", Access: Public, Summary: "transparent referral notice", Handle: s.handlePublicReferral},
		{Method: G, Path: "/internal/tls-ask", Access: Internal, Summary: "reverse proxy: may a certificate be obtained for this host", Handle: s.handleTLSAsk},

		{Method: G, Path: "/v1/public/pricing", Access: Public, Summary: "plans and prices (draft or approved) for the public pricing page", Handle: s.handlePublicPricing},
		{Method: G, Path: "/v1/public/legal", Access: Public, Summary: "current terms and privacy versions", Handle: s.handlePublicLegal},

		// customer accounts (D24 item 9): web cookie or app bearer token
		{Method: P, Path: "/v1/customer/signup", Access: Public, Summary: "sign up with email and password (same answer for existing emails)", Handle: s.handleCustomerSignup},
		{Method: P, Path: "/v1/customer/verify", Access: Public, Summary: "confirm an email address (sign-up or change) with the emailed token", Handle: s.handleCustomerVerify},
		{Method: P, Path: "/v1/customer/verify/resend", Access: Public, Summary: "send the verification email again (generic answer)", Handle: s.handleCustomerResend},
		{Method: P, Path: "/v1/customer/login", Access: Public, Summary: "sign in: web gets a cookie, app gets access and refresh tokens", Handle: s.handleCustomerLogin},
		{Method: P, Path: "/v1/customer/token/refresh", Access: Public, Summary: "rotate the app's refresh token (installation-bound, reuse revokes)", Handle: s.handleCustomerRefresh},
		{Method: P, Path: "/v1/customer/password/reset", Access: Public, Summary: "start a password reset by email (generic answer)", Handle: s.handleCustomerResetStart},
		{Method: P, Path: "/v1/customer/password/reset/finish", Access: Public, Summary: "set a new password with the emailed token", Handle: s.handleCustomerResetFinish},
		{Method: G, Path: "/v1/customer/session", Access: Customer, Summary: "current customer session (and the web CSRF token)", Handle: s.handleCustomerSession},
		{Method: G, Path: "/v1/customer/me", Access: Customer, Summary: "own account, licence, sanitized pairs, purchases, sessions", Handle: s.handleCustomerMe},
		{Method: P, Path: "/v1/customer/logout", Access: Customer, Summary: "sign out this session", Handle: s.handleCustomerLogout},
		{Method: P, Path: "/v1/customer/logout-all", Access: Customer, Summary: "sign out every session", Handle: s.handleCustomerLogoutAll},
		{Method: P, Path: "/v1/customer/sessions/{id}/revoke", Access: Customer, Summary: "sign out one of own sessions", Handle: s.handleCustomerRevokeSession},
		{Method: P, Path: "/v1/customer/password", Access: Customer, Summary: "change password (current password needed)", Handle: s.handleCustomerPassword},
		{Method: P, Path: "/v1/customer/email", Access: Customer, Summary: "change email: a link goes to the new address", Handle: s.handleCustomerEmailChange},
		{Method: G, Path: "/v1/customer/wallet", Access: Customer, Summary: "own wallet, its entries and the plans the wallet can buy", Handle: s.handleCustomerWallet},
		{Method: P, Path: "/v1/customer/redeem", Access: Customer, Summary: "redeem an activation code from a reseller", Handle: s.handleCustomerRedeem},
		{Method: P, Path: "/v1/customer/wallet/buy", Access: Customer, Summary: "buy a plan with the wallet balance (website)", Handle: s.handleCustomerBuy},
		{Method: P, Path: "/v1/customer/locale", Access: Customer, Summary: "set language", Handle: s.handleCustomerLocale},
		{Method: P, Path: "/v1/customer/deletion", Access: Customer, Summary: "request account deletion after the grace period", Handle: s.handleCustomerDeletion},
		{Method: P, Path: "/v1/customer/deletion/cancel", Access: Customer, Summary: "cancel a pending deletion", Handle: s.handleCustomerDeletionCancel},

		// authentication
		{Method: P, Path: "/v1/auth/login", Access: Public, Summary: "sign in with email and password", Handle: s.handleLogin},
		{Method: P, Path: "/v1/auth/invite/info", Access: Public, Summary: "describe an invitation link", Handle: s.handleInviteInfo},
		{Method: P, Path: "/v1/auth/invite/accept", Access: Public, Summary: "set a password from an invitation link", Handle: s.handleInviteAccept},
		{Method: G, Path: "/v1/auth/session", Access: Partial, Summary: "current session, user, permissions and CSRF token", Handle: s.handleSession},
		{Method: P, Path: "/v1/auth/mfa/verify", Access: Partial, Summary: "second step: TOTP or recovery code", Handle: s.handleMFAVerify},
		{Method: P, Path: "/v1/auth/mfa/setup", Access: Partial, Summary: "start TOTP enrolment", Handle: s.handleMFASetup},
		{Method: P, Path: "/v1/auth/mfa/activate", Access: Partial, Summary: "confirm TOTP enrolment; returns recovery codes once", Handle: s.handleMFAActivate},
		{Method: P, Path: "/v1/auth/mfa/disable", Access: Full, Reauth: true, Summary: "turn off own TOTP when the policy allows", Handle: s.handleMFADisable},
		{Method: P, Path: "/v1/auth/logout", Access: Partial, Summary: "sign out", Handle: s.handleLogout},
		{Method: P, Path: "/v1/auth/reauth", Access: Full, Summary: "confirm password and code for sensitive actions", Handle: s.handleReauth},
		{Method: P, Path: "/v1/auth/password", Access: Full, Reauth: true, Summary: "change own password", Handle: s.handleChangePassword},
		{Method: P, Path: "/v1/auth/sessions/revoke-others", Access: Full, Summary: "sign out other sessions", Handle: s.handleRevokeOtherSessions},
		{Method: P, Path: "/v1/auth/locale", Access: Full, Summary: "set own interface language", Handle: s.handleSetLocale},

		// admin: dashboard, settings, staff, audit
		{Method: G, Path: "/v1/admin/dashboard", Access: Full, Perm: authz.DashboardView, Summary: "role-scoped figures", Handle: s.handleDashboard},
		{Method: G, Path: "/v1/admin/mail-settings", Access: Full, Perm: authz.SettingsWrite, Summary: "email provider settings (secrets shown only as set or not set)", Handle: s.handleGetMailSettings},
		{Method: D, Path: "/v1/admin/mail-settings", Access: Full, Perm: authz.SettingsWrite, Reauth: true, Summary: "choose the email provider and sender; secrets are write-only", Handle: s.handlePutMailSettings},
		{Method: P, Path: "/v1/admin/mail-settings/remove-secret", Access: Full, Perm: authz.SettingsWrite, Reauth: true, Summary: "remove the stored SMTP password or Resend API key", Handle: s.handleRemoveMailSecret},
		{Method: P, Path: "/v1/admin/mail-settings/test", Access: Full, Perm: authz.SettingsWrite, Summary: "send a test email now; answers the outcome class only", Handle: s.handleTestMail},
		{Method: G, Path: "/v1/admin/settings", Access: Full, Perm: authz.SettingsRead, Summary: "settings with their source", Handle: s.handleGetSettings},
		{Method: PA, Path: "/v1/admin/settings", Access: Full, Perm: authz.SettingsWrite, Reauth: true, Summary: "change brand, domain and business settings", Handle: s.handlePatchSettings},
		{Method: G, Path: "/v1/admin/staff", Access: Full, Perm: authz.StaffManage, Summary: "list panel users", Handle: s.handleListStaff},
		{Method: P, Path: "/v1/admin/staff", Access: Full, Perm: authz.StaffManage, Reauth: true, Summary: "invite a panel user", Handle: s.handleCreateStaff},
		{Method: G, Path: "/v1/admin/staff/{id}", Access: Full, Perm: authz.StaffManage, Summary: "one panel user", Handle: s.handleGetStaff},
		{Method: PA, Path: "/v1/admin/staff/{id}", Access: Full, Perm: authz.StaffManage, Reauth: true, Summary: "change name, role or status", Handle: s.handlePatchStaff},
		{Method: P, Path: "/v1/admin/staff/{id}/access-link", Access: Full, Perm: authz.StaffManage, Reauth: true, Summary: "issue a new set-password link", Handle: s.handleResetAccess},
		{Method: P, Path: "/v1/admin/staff/{id}/reset-mfa", Access: Full, Perm: authz.StaffManage, Reauth: true, Summary: "reset another user's TOTP", Handle: s.handleResetMFA},
		{Method: P, Path: "/v1/admin/staff/{id}/unlock", Access: Full, Perm: authz.StaffManage, Summary: "end a sign-in lockout", Handle: s.handleUnlockStaff},
		{Method: G, Path: "/v1/admin/audit", Access: Full, Perm: authz.AuditRead, Summary: "audit history", Handle: s.handleListAudit},
		{Method: G, Path: "/v1/admin/audit/verify", Access: Full, Perm: authz.AuditRead, Summary: "recompute the audit hash chain", Handle: s.handleVerifyAudit},

		// customer accounts, entitlements, purchases, pairs
		{Method: G, Path: "/v1/admin/accounts", Access: Full, Perm: authz.AccountsRead, Summary: "list customer accounts", Handle: s.handleListAccounts},
		{Method: P, Path: "/v1/admin/accounts", Access: Full, Perm: authz.AccountsWrite, Summary: "create a customer account", Handle: s.handleCreateAccount},
		{Method: G, Path: "/v1/admin/accounts/{id}", Access: Full, Perm: authz.AccountsRead, Summary: "account with entitlements, purchases and pairs", Handle: s.handleGetAccount},
		{Method: P, Path: "/v1/admin/accounts/{id}/status", Access: Full, Perm: authz.AccountsWrite, Reauth: true, Summary: "mark deletion requested or active", Handle: s.handleAccountStatus},
		{Method: P, Path: "/v1/admin/accounts/{id}/grants", Access: Full, Perm: authz.EntitlementsAdjust, Reauth: true, Idempotent: true, Summary: "manual entitlement adjustment", Handle: s.handleManualGrant},
		{Method: P, Path: "/v1/admin/grants/{grant_id}/revoke", Access: Full, Perm: authz.EntitlementsAdjust, Reauth: true, Idempotent: true, Summary: "revoke a manual grant", Handle: s.handleRevokeGrant},
		{Method: P, Path: "/v1/admin/accounts/{id}/purchases", Access: Full, Perm: authz.PurchasesRecord, Reauth: true, Idempotent: true, Summary: "record a manual sale (no payment provider)", Handle: s.handleRecordPurchase},
		{Method: P, Path: "/v1/admin/purchases/{id}/refunds", Access: Full, Perm: authz.PurchasesRecord, Reauth: true, Idempotent: true, Summary: "record a refund", Handle: s.handleRecordRefund},
		{Method: G, Path: "/v1/admin/device-pairs", Access: Full, Perm: authz.PairsRead, Summary: "sanitized compatibility facts", Handle: s.handleListPairs},
		{Method: P, Path: "/v1/admin/device-pairs/{id}/release", Access: Full, Perm: authz.PairsRelease, Reauth: true, Summary: "record a released licence seat", Handle: s.handleReleasePair},

		// catalogue
		{Method: G, Path: "/v1/admin/products", Access: Full, Perm: authz.CatalogRead, Summary: "products and draft prices", Handle: s.handleListProducts},
		{Method: P, Path: "/v1/admin/products", Access: Full, Perm: authz.CatalogWrite, Summary: "create a product", Handle: s.handleCreateProduct},
		{Method: PA, Path: "/v1/admin/products/{id}", Access: Full, Perm: authz.CatalogWrite, Summary: "rename or (de)activate", Handle: s.handlePatchProduct},
		{Method: D, Path: "/v1/admin/products/{id}/prices", Access: Full, Perm: authz.CatalogWrite, Summary: "set a draft price (back to DRAFT if it changes)", Handle: s.handlePutPrice},
		{Method: P, Path: "/v1/admin/products/{id}/prices/approve", Access: Full, Perm: authz.PricingApprove, Reauth: true, Summary: "approve a draft price (owner decision; charges nothing)", Handle: s.handleApprovePrice},
		{Method: G, Path: "/v1/admin/products/{id}/price-history", Access: Full, Perm: authz.CatalogRead, Summary: "append-only price history", Handle: s.handlePriceHistory},
		{Method: D, Path: "/v1/admin/products/{id}/trial", Access: Full, Perm: authz.CatalogWrite, Summary: "set the trial rule", Handle: s.handlePutTrial},
		{Method: G, Path: "/v1/admin/discount-codes", Access: Full, Perm: authz.CatalogRead, Summary: "list discount codes", Handle: s.handleListDiscounts},
		{Method: P, Path: "/v1/admin/discount-codes", Access: Full, Perm: authz.CatalogWrite, Reauth: true, Summary: "create a discount code (optionally a reseller's)", Handle: s.handleCreateDiscount},
		{Method: PA, Path: "/v1/admin/discount-codes/{id}", Access: Full, Perm: authz.CatalogWrite, Reauth: true, Summary: "deactivate or end a discount code", Handle: s.handlePatchDiscount},

		// support
		{Method: G, Path: "/v1/admin/support/cases", Access: Full, Perm: authz.SupportRead, Summary: "list cases", Handle: s.handleListCases},
		{Method: P, Path: "/v1/admin/support/cases", Access: Full, Perm: authz.SupportWrite, Summary: "open a case", Handle: s.handleCreateCase},
		{Method: G, Path: "/v1/admin/support/cases/{id}", Access: Full, Perm: authz.SupportRead, Summary: "case with notes and diagnostics", Handle: s.handleGetCase},
		{Method: PA, Path: "/v1/admin/support/cases/{id}", Access: Full, Perm: authz.SupportWrite, Summary: "change status, priority, category or assignee", Handle: s.handlePatchCase},
		{Method: P, Path: "/v1/admin/support/cases/{id}/notes", Access: Full, Perm: authz.SupportWrite, Summary: "add an internal note", Handle: s.handleAddNote},
		{Method: P, Path: "/v1/admin/support/cases/{id}/diagnostics", Access: Full, Perm: authz.SupportWrite, Summary: "attach reviewed allowlisted diagnostics", Handle: s.handleAddDiagnostics},

		// releases
		{Method: G, Path: "/v1/admin/releases", Access: Full, Perm: authz.ReleasesRead, Summary: "releases and version adoption", Handle: s.handleListReleases},
		{Method: P, Path: "/v1/admin/releases", Access: Full, Perm: authz.ReleasesWrite, Summary: "draft a release record", Handle: s.handleCreateRelease},
		{Method: P, Path: "/v1/admin/releases/{id}/status", Access: Full, Perm: authz.ReleasesWrite, Reauth: true, Summary: "move a release record", Handle: s.handleReleaseStatus},

		// resellers (admin side)
		{Method: G, Path: "/v1/admin/resellers", Access: Full, Perm: authz.ResellersRead, Summary: "list resellers", Handle: s.handleListResellers},
		{Method: P, Path: "/v1/admin/resellers", Access: Full, Perm: authz.ResellersWrite, Reauth: true, Summary: "create a reseller and invite its owner", Handle: s.handleCreateReseller},
		{Method: G, Path: "/v1/admin/resellers/{id}", Access: Full, Perm: authz.ResellersRead, Summary: "reseller with users, balances and payouts", Handle: s.handleGetReseller},
		{Method: PA, Path: "/v1/admin/resellers/{id}", Access: Full, Perm: authz.ResellersWrite, Reauth: true, Summary: "change a reseller", Handle: s.handlePatchReseller},
		{Method: P, Path: "/v1/admin/resellers/{id}/referral-code", Access: Full, Perm: authz.ResellersWrite, Reauth: true, Summary: "issue a new referral code", Handle: s.handleRotateReferralCode},
		{Method: P, Path: "/v1/admin/resellers/{id}/staff", Access: Full, Perm: authz.ResellersWrite, Reauth: true, Summary: "invite a reseller user", Handle: s.handleCreateResellerStaff},
		{Method: G, Path: "/v1/admin/resellers/{id}/statement.csv", Access: Full, Perm: authz.ResellersRead, Summary: "statement export", Handle: s.handleAdminStatement},
		{Method: G, Path: "/v1/admin/commissions", Access: Full, Perm: authz.ResellersRead, Summary: "commission ledger", Handle: s.handleAdminListCommissions},
		{Method: P, Path: "/v1/admin/commissions/approve", Access: Full, Perm: authz.CommissionsManage, Reauth: true, Idempotent: true, Summary: "approve eligible entries", Handle: s.handleApproveCommissions},
		{Method: P, Path: "/v1/admin/commissions/{id}/reverse", Access: Full, Perm: authz.CommissionsManage, Reauth: true, Idempotent: true, Summary: "reverse an unpaid entry", Handle: s.handleReverseCommission},
		{Method: G, Path: "/v1/admin/payouts", Access: Full, Perm: authz.ResellersRead, Summary: "payout requests", Handle: s.handleAdminListPayouts},
		{Method: P, Path: "/v1/admin/payouts/{id}/approve", Access: Full, Perm: authz.CommissionsManage, Reauth: true, Idempotent: true, Summary: "approve a payout request", Handle: s.handleApprovePayout},
		{Method: P, Path: "/v1/admin/payouts/{id}/reject", Access: Full, Perm: authz.CommissionsManage, Reauth: true, Idempotent: true, Summary: "reject a payout request", Handle: s.handleRejectPayout},
		{Method: P, Path: "/v1/admin/payouts/{id}/mark-paid", Access: Full, Perm: authz.CommissionsManage, Reauth: true, Idempotent: true, Summary: "record a manual transfer", Handle: s.handleMarkPayoutPaid},

		// prepaid model: packages, wallets, top-ups, codes, gifts (ADR-0012 §15)
		{Method: G, Path: "/v1/admin/packages", Access: Full, Perm: authz.CatalogRead, Summary: "reseller packages of activation codes", Handle: s.handleListPackages},
		{Method: P, Path: "/v1/admin/packages", Access: Full, Perm: authz.CatalogWrite, Summary: "create a package", Handle: s.handleCreatePackage},
		{Method: PA, Path: "/v1/admin/packages/{id}", Access: Full, Perm: authz.CatalogWrite, Summary: "change a package (name, price, size, active)", Handle: s.handlePatchPackage},
		{Method: G, Path: "/v1/admin/resellers/{id}/wallet", Access: Full, Perm: authz.ResellersRead, Summary: "reseller wallet, entries, code counts and top-up requests", Handle: s.handleAdminResellerWallet},
		{Method: G, Path: "/v1/admin/resellers/{id}/codes", Access: Full, Perm: authz.ResellersRead, Summary: "reseller activation codes (last 4 characters only)", Handle: s.handleAdminResellerCodes},
		{Method: P, Path: "/v1/admin/resellers/{id}/credit-limit", Access: Full, Perm: authz.ResellersWrite, Reauth: true, Summary: "set how far below zero a reseller may buy", Handle: s.handleSetCreditLimit},
		{Method: P, Path: "/v1/admin/resellers/{id}/codes/refund", Access: Full, Perm: authz.WalletsManage, Reauth: true, Idempotent: true, Summary: "take back unused codes and return their price to the wallet", Handle: s.handleRefundCodes},
		{Method: G, Path: "/v1/admin/accounts/{id}/wallet", Access: Full, Perm: authz.AccountsRead, Summary: "customer wallet and entries", Handle: s.handleAdminAccountWallet},
		{Method: P, Path: "/v1/admin/wallets/adjust", Access: Full, Perm: authz.WalletsManage, Reauth: true, Idempotent: true, Summary: "credit or debit a reseller's or a customer's wallet", Handle: s.handleWalletAdjust},
		{Method: G, Path: "/v1/admin/wallets/debtors", Access: Full, Perm: authz.WalletsManage, Summary: "resellers below zero", Handle: s.handleDebtors},
		{Method: G, Path: "/v1/admin/wallet-topups", Access: Full, Perm: authz.WalletsManage, Summary: "reseller top-up requests", Handle: s.handleListTopups},
		{Method: P, Path: "/v1/admin/wallet-topups/{id}/approve", Access: Full, Perm: authz.WalletsManage, Reauth: true, Idempotent: true, Summary: "approve a checked transfer and credit the wallet", Handle: s.handleDecideTopup(true)},
		{Method: P, Path: "/v1/admin/wallet-topups/{id}/reject", Access: Full, Perm: authz.WalletsManage, Reauth: true, Idempotent: true, Summary: "reject a top-up request", Handle: s.handleDecideTopup(false)},
		{Method: G, Path: "/v1/admin/gifts", Access: Full, Perm: authz.GiftsSend, Summary: "gifts sent", Handle: s.handleListGifts},
		{Method: P, Path: "/v1/admin/gifts", Access: Full, Perm: authz.GiftsSend, Reauth: true, Idempotent: true, Summary: "give credit, a plan or codes to one or all customers or resellers", Handle: s.handleSendGift},

		// reseller portal (own business only)
		{Method: G, Path: "/v1/portal/overview", Access: Full, Perm: authz.PortalView, Summary: "own wallet, code counts and packages", Handle: s.handlePortalOverview},
		{Method: G, Path: "/v1/portal/codes", Access: Full, Perm: authz.PortalView, Summary: "own activation codes (usable ones in full)", Handle: s.handlePortalCodes},
		{Method: G, Path: "/v1/portal/wallet", Access: Full, Perm: authz.PortalView, Summary: "own wallet entries", Handle: s.handlePortalWallet},
		{Method: P, Path: "/v1/portal/packages/{id}/buy", Access: Full, Perm: authz.PortalWallet, Idempotent: true, Summary: "buy a package with the wallet (within the credit limit)", Handle: s.handlePortalBuyPackage},
		{Method: G, Path: "/v1/portal/topups", Access: Full, Perm: authz.PortalView, Summary: "own top-up requests", Handle: s.handlePortalTopups},
		{Method: P, Path: "/v1/portal/topups", Access: Full, Perm: authz.PortalWallet, Summary: "report a transfer for finance to check", Handle: s.handlePortalRequestTopup},
	}
}
