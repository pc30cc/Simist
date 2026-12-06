package authz

import "testing"

func TestResellerRolesHaveOnlyPortalPermissions(t *testing.T) {
	for _, r := range []Role{ResellerOwner, ResellerStaff} {
		for _, p := range Permissions(r) {
			if p != PortalView && p != PortalRegister && p != PortalFinance {
				t.Fatalf("%s has non-portal permission %s", r, p)
			}
		}
	}
}

func TestAdminRolesHaveNoPortalPermissions(t *testing.T) {
	for _, r := range AllRoles {
		if r.IsReseller() {
			continue
		}
		for _, p := range []Permission{PortalView, PortalRegister, PortalFinance} {
			if Allowed(r, p) {
				t.Fatalf("%s has %s", r, p)
			}
		}
	}
}

func TestOnlySuperAdminManagesStaffAndSettings(t *testing.T) {
	for _, r := range AllRoles {
		for _, p := range []Permission{StaffManage, SettingsWrite, ResellersWrite, EntitlementsAdjustU, PricingApprove} {
			if Allowed(r, p) != (r == SuperAdmin) {
				t.Fatalf("%s/%s", r, p)
			}
		}
	}
}

func TestReadonlyCannotMutate(t *testing.T) {
	for _, p := range Permissions(SupportReadonly) {
		switch p {
		case DashboardView, AccountsRead, PairsRead, CatalogRead, SupportRead, ReleasesRead, SettingsRead:
		default:
			t.Fatalf("support_readonly has %s", p)
		}
	}
}

func TestMFA(t *testing.T) {
	for _, r := range AllRoles {
		if r.MFAEnforceable() != (r != ResellerStaff) {
			t.Fatalf("%s", r)
		}
	}
	if Role("nope").Valid() {
		t.Fatal("unknown role valid")
	}
}
