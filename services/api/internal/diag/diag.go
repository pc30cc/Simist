// Package diag validates reviewed diagnostics against a fixed allowlist, so a diagnostics upload cannot become a
// back door to communication data (spec §28). Free text, phone numbers, message bodies, contacts, call history,
// keys and identifiers are not representable: every key has a type and a bounded value set.
package diag

import (
	"encoding/json"
	"fmt"
	"regexp"
	"sort"
)

type kind int

const (
	kVersion kind = iota
	kOS
	kEnum
	kCount
	kBool
)

type field struct {
	k    kind
	enum []string
}

var (
	reVersion = regexp.MustCompile(`^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,4}$`)
	reOS      = regexp.MustCompile(`^(Android|iOS) [0-9]{1,2}(\.[0-9]{1,2}){0,2}$`)
)

var allowlist = map[string]field{
	"gateway_app_version":         {k: kVersion},
	"companion_app_version":       {k: kVersion},
	"gateway_os":                  {k: kOS},
	"companion_os":                {k: kOS},
	"link_state":                  {k: kEnum, enum: []string{"IDLE", "CONNECTING", "AUTHENTICATING", "NEGOTIATING", "READY", "DEGRADED", "CLOSED"}},
	"transport":                   {k: kEnum, enum: []string{"gatt", "l2cap", "none"}},
	"compatibility":               {k: kEnum, enum: []string{"COMPATIBLE", "LIMITED", "UNSUPPORTED", "UNKNOWN"}},
	"reconnects_24h":              {k: kCount},
	"handshake_failures_24h":      {k: kCount},
	"permission_sms_granted":      {k: kBool},
	"permission_phone_granted":    {k: kBool},
	"battery_optimization_exempt": {k: kBool},
	"background_refresh_enabled":  {k: kBool},
}

// AllowedKeys lists the accepted keys (for the UI and the OpenAPI description).
func AllowedKeys() []string {
	out := make([]string, 0, len(allowlist))
	for k := range allowlist {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

// Validate returns a normalized copy or an error naming the first refused key.
func Validate(in map[string]json.RawMessage) (map[string]any, error) {
	if len(in) == 0 || len(in) > len(allowlist) {
		return nil, fmt.Errorf("diagnostics must have 1..%d allowlisted keys", len(allowlist))
	}
	out := map[string]any{}
	for k, raw := range in {
		f, ok := allowlist[k]
		if !ok {
			return nil, fmt.Errorf("key %q is not allowlisted", k)
		}
		switch f.k {
		case kVersion, kOS, kEnum:
			var s string
			if err := json.Unmarshal(raw, &s); err != nil {
				return nil, fmt.Errorf("key %q must be a string", k)
			}
			switch {
			case f.k == kVersion && !reVersion.MatchString(s),
				f.k == kOS && !reOS.MatchString(s),
				f.k == kEnum && !contains(f.enum, s):
				return nil, fmt.Errorf("key %q has a value outside its allowed form", k)
			}
			out[k] = s
		case kCount:
			var n int64
			if err := json.Unmarshal(raw, &n); err != nil || n < 0 || n > 100000 {
				return nil, fmt.Errorf("key %q must be an integer 0..100000", k)
			}
			out[k] = n
		case kBool:
			var b bool
			if err := json.Unmarshal(raw, &b); err != nil {
				return nil, fmt.Errorf("key %q must be true or false", k)
			}
			out[k] = b
		}
	}
	return out, nil
}

func contains(xs []string, s string) bool {
	for _, x := range xs {
		if x == s {
			return true
		}
	}
	return false
}
