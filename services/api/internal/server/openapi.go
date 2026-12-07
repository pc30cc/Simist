package server

import (
	"fmt"
	"sort"
	"strings"
)

// OpenAPI renders the contract (OpenAPI 3.1) from the route table, so the document and the server cannot drift:
// openapi_test.go fails when openapi/openapi.yaml differs from this output (regenerate with
// `go run ./cmd/api openapi > openapi/openapi.yaml`).
func (s *Server) OpenAPI() string {
	var b strings.Builder
	w := func(f string, a ...any) { fmt.Fprintf(&b, f+"\n", a...) }
	w("# Generated from internal/server/routes.go by `api openapi`. Do not edit by hand.")
	w("openapi: 3.1.0")
	w("info:")
	w("  title: Admin and reseller API")
	w("  version: 1.0.0")
	w("  description: >-")
	w("    Administration and reseller API (ADR-0012). Session cookie (HttpOnly, SameSite=Strict, host-only) plus")
	w("    X-CSRF-Token on every unsafe method. x-permission names the role permission checked on the server;")
	w("    x-reauth means a password+TOTP confirmation within the last 10 minutes; x-idempotent means an")
	w("    Idempotency-Key header is required. Request bodies reject unknown fields. No endpoint accepts or returns")
	w("    pairing keys, QR contents, session material, SMS, contacts, call logs, call audio or phone numbers.")
	w("servers:")
	w("  - url: /")
	w("components:")
	w("  securitySchemes:")
	w("    session:")
	w("      type: apiKey")
	w("      in: cookie")
	w("      name: __Host-panel_session")
	w("    customerBearer:")
	w("      type: http")
	w("      scheme: bearer")
	w("      description: >-")
	w("        App access token (15 minutes) from /v1/customer/login with client=app; renew with")
	w("        /v1/customer/token/refresh (rotating refresh token, bound to the installation id; reuse revokes).")
	w("    customerCookie:")
	w("      type: apiKey")
	w("      in: cookie")
	w("      name: __Host-customer_session")
	w("      description: Web customer area; unsafe methods also need X-CSRF-Token from /v1/customer/session.")
	w("  parameters:")
	w("    IdempotencyKey:")
	w("      name: Idempotency-Key")
	w("      in: header")
	w("      required: true")
	w("      schema: {type: string, minLength: 8, maxLength: 128}")
	w("    CSRF:")
	w("      name: X-CSRF-Token")
	w("      in: header")
	w("      required: true")
	w("      schema: {type: string}")
	w("    Limit:")
	w("      name: limit")
	w("      in: query")
	w("      schema: {type: integer, minimum: 1, maximum: 100, default: 25}")
	w("    Offset:")
	w("      name: offset")
	w("      in: query")
	w("      schema: {type: integer, minimum: 0, default: 0}")
	w("  schemas:")
	w("    Error:")
	w("      type: object")
	w("      required: [error]")
	w("      properties:")
	w("        error:")
	w("          type: object")
	w("          required: [code, message]")
	w("          properties:")
	w("            code:")
	w("              type: string")
	w("              enum: [unauthenticated, mfa_required, mfa_enrollment_required, forbidden, reauth_required,")
	w("                csrf_failed, not_found, validation_failed, conflict, immutable, idempotency_key_required,")
	w("                idempotency_key_reused, idempotency_in_progress, rate_limited, invalid_credentials, invalid_code,")
	w("                invite_invalid, reseller_inactive, payload_too_large, timeout, not_ready, internal, email_unverified,")
	w("                token_invalid, refresh_invalid]")
	w("            message: {type: string}")
	w("            field: {type: string}")
	b.WriteString(customerSchemaYAML)
	w("  headers:")
	w("    RetryAfter:")
	w("      description: Seconds to wait before retrying (sent with 429).")
	w("      schema: {type: integer, minimum: 1}")
	w("  responses:")
	w("    RateLimited:")
	w("      description: rate_limited")
	w("      headers:")
	w("        Retry-After: {$ref: '#/components/headers/RetryAfter'}")
	w("      content:")
	w("        application/json:")
	w("          schema: {$ref: '#/components/schemas/Error'}")
	w("    Error:")
	w("      description: Typed error")
	w("      content:")
	w("        application/json:")
	w("          schema: {$ref: '#/components/schemas/Error'}")
	w("paths:")
	byPath := map[string][]Route{}
	var paths []string
	for _, r := range s.routes {
		if r.Access == Internal {
			continue
		}
		if _, ok := byPath[r.Path]; !ok {
			paths = append(paths, r.Path)
		}
		byPath[r.Path] = append(byPath[r.Path], r)
	}
	sort.Strings(paths)
	for _, p := range paths {
		w("  %s:", p)
		rs := byPath[p]
		sort.Slice(rs, func(i, j int) bool { return rs[i].Method < rs[j].Method })
		for _, r := range rs {
			m := strings.ToLower(r.Method)
			unsafe := m != "get"
			w("    %s:", m)
			w("      summary: %q", r.Summary)
			w("      operationId: %s", opID(r))
			switch r.Access {
			case Public:
				w("      security: []")
				w("      x-access: public")
			case Partial:
				w("      security: [{session: []}]")
				w("      x-access: session (MFA step may still be pending)")
			case Full:
				w("      security: [{session: []}]")
				w("      x-access: full session")
			case Customer:
				w("      security: [{customerBearer: []}, {customerCookie: []}]")
				w("      x-access: signed-in customer (app bearer token, or web cookie + X-CSRF-Token)")
			}
			if r.Perm != "" {
				w("      x-permission: %s", r.Perm)
			}
			if r.Reauth {
				w("      x-reauth: true")
			}
			if r.Idempotent {
				w("      x-idempotent: true")
			}
			var params []string
			for _, seg := range strings.Split(p, "/") {
				if strings.HasPrefix(seg, "{") {
					params = append(params, strings.Trim(seg, "{}"))
				}
			}
			if len(params) > 0 || (unsafe && r.Access != Public && r.Access != Customer) || r.Idempotent || (!unsafe && strings.Contains(r.Summary, "list")) {
				w("      parameters:")
				for _, pa := range params {
					format := "uuid"
					if pa == "code" {
						format = "referral-code"
					}
					w("        - {name: %s, in: path, required: true, schema: {type: string, format: %s}}", pa, format)
				}
				if unsafe && r.Access != Public && r.Access != Customer {
					w("        - $ref: '#/components/parameters/CSRF'")
				}
				if r.Idempotent {
					w("        - $ref: '#/components/parameters/IdempotencyKey'")
				}
				if !unsafe && strings.Contains(r.Summary, "list") {
					w("        - $ref: '#/components/parameters/Limit'")
					w("        - $ref: '#/components/parameters/Offset'")
				}
			}
			if op, ok := customerOps[r.Method+" "+r.Path]; ok {
				if op.req != "" {
					w("      requestBody:")
					w("        required: true")
					w("        content:")
					w("          application/json:")
					w("            schema: {$ref: '#/components/schemas/%s'}", op.req)
				}
				if op.note != "" {
					w("      description: %q", op.note)
				}
				w("      responses:")
				if op.resp == "" {
					w("        '%s': {description: Done}", op.status)
				} else {
					w("        '%s': {description: OK, content: {application/json: {schema: {$ref: '#/components/schemas/%s'}}}}", op.status, op.resp)
				}
				codes := make([]string, 0, len(op.errs))
				for k := range op.errs {
					codes = append(codes, k)
				}
				sort.Strings(codes)
				for _, k := range codes {
					if k == "429" {
						w("        '429': {$ref: '#/components/responses/RateLimited'}")
						continue
					}
					w("        '%s':", k)
					w("          description: %q", op.errs[k])
					w("          content: {application/json: {schema: {$ref: '#/components/schemas/Error'}}}")
				}
				w("        default: {$ref: '#/components/responses/Error'}")
				continue
			}
			if unsafe {
				w("      requestBody:")
				w("        content:")
				w("          application/json:")
				w("            schema: {type: object, additionalProperties: false}")
			}
			w("      responses:")
			switch {
			case strings.HasSuffix(p, ".csv"):
				w("        '200': {description: 'CSV, UTF-8 with BOM, formula cells neutralised', content: {text/csv: {}}}")
			case m == "post" && (strings.HasSuffix(p, "/logout") || strings.HasSuffix(p, "/password") ||
				strings.HasSuffix(p, "/locale") || strings.HasSuffix(p, "/accept")):
				w("        '204': {description: Done}")
			default:
				w("        '2XX': {description: JSON result, content: {application/json: {schema: {type: object}}}}")
			}
			w("        default: {$ref: '#/components/responses/Error'}")
		}
	}
	return b.String()
}

func opID(r Route) string {
	parts := []string{strings.ToLower(r.Method)}
	for _, seg := range strings.Split(strings.TrimPrefix(r.Path, "/"), "/") {
		seg = strings.Trim(seg, "{}")
		seg = strings.NewReplacer("-", "_", ".", "_").Replace(seg)
		parts = append(parts, seg)
	}
	return strings.Join(parts, "_")
}
