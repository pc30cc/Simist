// Package authz is the single role → permission table. Every API route names one permission and the server checks
// it on every request (spec §24, §28: least privilege, server-side authorization). There is no impersonation
// permission: no role can act as another user.
package authz

type Role string

const (
	SupportReadonly       Role = "support_readonly"
	SupportLicenseLimited Role = "support_license_limited"
	Finance               Role = "finance"
	ReleaseManager        Role = "release_manager"
	SuperAdmin            Role = "super_admin"
	ResellerOwner         Role = "reseller_owner"
	ResellerStaff         Role = "reseller_staff"
)

var AllRoles = []Role{SupportReadonly, SupportLicenseLimited, Finance, ReleaseManager, SuperAdmin, ResellerOwner, ResellerStaff}

func (r Role) Valid() bool {
	for _, x := range AllRoles {
		if x == r {
			return true
		}
	}
	return false
}

// IsReseller: reseller roles are scoped to their own reseller; the scope comes from the session, never the request.
func (r Role) IsReseller() bool { return r == ResellerOwner || r == ResellerStaff }

// MFAEnforceable: the roles that must use TOTP when the super_admin setting require_mfa is on (every
// administrative role and the reseller owner, who requests payouts). The setting is off by default (owner
// decision D24 item 8); anyone may still enrol TOTP voluntarily.
func (r Role) MFAEnforceable() bool { return r != ResellerStaff }

type Permission string

const (
	DashboardView       Permission = "dashboard.view"
	AccountsRead        Permission = "accounts.read"
	AccountsWrite       Permission = "accounts.write"
	EntitlementsAdjust  Permission = "entitlements.adjust"       // manual grants/revocations (limited for support)
	EntitlementsAdjustU Permission = "entitlements.adjust_unlim" // no duration limit
	PairsRead           Permission = "pairs.read"
	PairsRelease        Permission = "pairs.release"
	PurchasesRecord     Permission = "purchases.record"
	CatalogRead         Permission = "catalog.read"
	CatalogWrite        Permission = "catalog.write"
	PricingApprove      Permission = "pricing.approve" // marks a draft price as approved by the owner
	SupportRead         Permission = "support.read"
	SupportWrite        Permission = "support.write"
	ReleasesRead        Permission = "releases.read"
	ReleasesWrite       Permission = "releases.write"
	ResellersRead       Permission = "resellers.read"
	ResellersWrite      Permission = "resellers.write"
	CommissionsManage   Permission = "commissions.manage"
	AuditRead           Permission = "audit.read"
	SettingsRead        Permission = "settings.read"
	SettingsWrite       Permission = "settings.write"
	StaffManage         Permission = "staff.manage"
	WalletsManage       Permission = "wallets.manage" // credit/debit wallets, approve top-ups, refund unused codes
	GiftsSend           Permission = "gifts.send"

	// Reseller portal: always limited to the caller's own reseller (prepaid model, ADR-0012 §15).
	PortalView   Permission = "portal.view"
	PortalWallet Permission = "portal.wallet" // buy packages, report top-ups
)

var table = map[Role][]Permission{
	SupportReadonly: {DashboardView, AccountsRead, PairsRead, CatalogRead, SupportRead, ReleasesRead, SettingsRead},
	SupportLicenseLimited: {DashboardView, AccountsRead, AccountsWrite, EntitlementsAdjust, PairsRead, PairsRelease,
		CatalogRead, SupportRead, SupportWrite, ReleasesRead, SettingsRead},
	Finance: {DashboardView, AccountsRead, PurchasesRecord, CatalogRead, CatalogWrite, ResellersRead,
		CommissionsManage, AuditRead, SettingsRead, WalletsManage},
	ReleaseManager: {DashboardView, CatalogRead, ReleasesRead, ReleasesWrite, SettingsRead},
	SuperAdmin: {DashboardView, AccountsRead, AccountsWrite, EntitlementsAdjust, EntitlementsAdjustU, PairsRead,
		PairsRelease, PurchasesRecord, CatalogRead, CatalogWrite, PricingApprove, SupportRead, SupportWrite, ReleasesRead,
		ReleasesWrite, ResellersRead, ResellersWrite, CommissionsManage, AuditRead, SettingsRead, SettingsWrite,
		StaffManage, WalletsManage, GiftsSend},
	ResellerOwner: {PortalView, PortalWallet},
	// No longer invited (one user per reseller since the prepaid model); kept so existing rows stay valid.
	ResellerStaff: {PortalView},
}

func Allowed(r Role, p Permission) bool {
	for _, x := range table[r] {
		if x == p {
			return true
		}
	}
	return false
}

func Permissions(r Role) []Permission {
	return append([]Permission(nil), table[r]...)
}

// SupportGrantLimitDays bounds a manual grant by support_license_limited.
const SupportGrantLimitDays = 31
