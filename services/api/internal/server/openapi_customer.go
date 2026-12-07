package server

// Field-level OpenAPI schemas for the customer API (the contract the mobile apps build against). Every
// /v1/customer/* route must have an entry here (openapi_test.go checks it).

type opSchema struct {
	req    string            // component schema name of the JSON body ("" = no body)
	status string            // success status
	resp   string            // component schema name of the JSON result ("" = no body)
	errs   map[string]string // HTTP status -> error codes and meaning
	note   string            // limits and behaviour, added to the operation description
}

// Shared error lists.
var (
	eBody   = map[string]string{"422": "validation_failed: a field is missing or outside its form (unknown fields are refused); field names it", "413": "payload_too_large"}
	eAuth   = map[string]string{"401": "unauthenticated: access token missing, invalid or expired (refresh it), or cookie session ended"}
	eCSRF   = map[string]string{"403": "csrf_failed (web cookie only)"}
	eRate   = map[string]string{"429": "rate_limited; see Retry-After"}
	eTokens = map[string]string{"404": "token_invalid: the link is invalid, used or expired"}
)

func merge(ms ...map[string]string) map[string]string {
	out := map[string]string{}
	for _, m := range ms {
		for k, v := range m {
			if old, ok := out[k]; ok {
				v = old + "; " + v
			}
			out[k] = v
		}
	}
	return out
}

var customerOps = map[string]opSchema{
	"POST /v1/customer/signup": {"CustomerSignup", "202", "Accepted", merge(eBody, eRate),
		"Same answer for new and existing emails. Limit: 5 per IP, refilling 1 a minute. A verification email goes to a new address; an existing unverified one gets a new link (same limits as resend); a verified one gets a notice (at most hourly)."},
	"POST /v1/customer/verify": {"Token", "200", "VerifyResult", merge(eBody, eTokens, eRate, map[string]string{"409": "conflict: the new address of an email change is now used by another account"}),
		"Limit: 20 per IP, refilling 10 a minute. Tokens: verification 48 h, email change 24 h; single use."},
	"POST /v1/customer/verify/resend": {"EmailOnly", "202", "Accepted", merge(eBody, eRate),
		"Always 202. Sends only to an existing, unverified, not deleted account. Limits: 5 per IP (refill 1/min); per account a 60 s cooldown and at most 5 links an hour (beyond that nothing is sent, the answer is unchanged). A new link invalidates the previous one."},
	"POST /v1/customer/login": {"CustomerLogin", "200", "CustomerLoginResult", merge(eBody, eRate, map[string]string{
		"401": "invalid_credentials: wrong email or password, unknown or deleted account, or locked (10 failures lock 15 min)",
		"403": "email_unverified: right password, address not confirmed yet (offer resend)"}),
		"Limits: 10 per IP and 5 per email, refilling at the same rate per minute. client=app returns tokens; client=web sets the cookie and returns csrf_token."},
	"POST /v1/customer/token/refresh": {"RefreshRequest", "200", "RefreshResult", merge(eBody, eRate, map[string]string{
		"401": "refresh_invalid: unknown, expired, other installation, deleted account, or reuse (the session is then revoked): sign in again"}),
		"Rotates both tokens. Grace: the immediately previous refresh token is accepted once within 60 s of its rotation (lost answer, HTTP retry) and returns a new pair; any older or repeated use revokes the session. Limit: 30 per IP (refill 30/min)."},
	"POST /v1/customer/password/reset": {"EmailOnly", "202", "Accepted", merge(eBody, eRate),
		"Always 202. Limits as resend (5 per IP refill 1/min; per account 60 s cooldown, 5 an hour). The link is valid 1 h."},
	"POST /v1/customer/password/reset/finish": {"ResetFinish", "200", "Result", merge(eBody, eTokens, eRate),
		"Sets the password, confirms the address, ends every session."},
	"GET /v1/customer/session":               {"", "200", "CustomerSessionInfo", eAuth, ""},
	"GET /v1/customer/me":                    {"", "200", "CustomerMe", eAuth, ""},
	"POST /v1/customer/logout":               {"", "204", "", merge(eAuth, eCSRF), ""},
	"POST /v1/customer/logout-all":           {"", "204", "", merge(eAuth, eCSRF), ""},
	"POST /v1/customer/sessions/{id}/revoke": {"", "204", "", merge(eAuth, eCSRF, map[string]string{"404": "not_found: no such active session of this account"}), ""},
	"POST /v1/customer/password": {"PasswordChange", "204", "", merge(eAuth, eCSRF, eBody, eRate, map[string]string{"401": "invalid_credentials: the current password is wrong"}),
		"Ends the other sessions. Current-password checks: 5 per account (refill 5/min)."},
	"POST /v1/customer/email": {"EmailChange", "202", "Accepted", merge(eAuth, eCSRF, eBody, eRate, map[string]string{"401": "invalid_credentials: the current password is wrong"}),
		"A link goes to the new address (24 h); the email changes when it is confirmed. Same answer if the address is taken."},
	"POST /v1/customer/locale": {"Locale", "204", "", merge(eAuth, eCSRF, eBody), ""},
	"GET /v1/customer/wallet":  {"", "200", "CustomerWallet", eAuth, "Website feature; the apps sell nothing and need not call it."},
	"POST /v1/customer/redeem": {"RedeemCode", "200", "LicenceAdded", merge(eAuth, eCSRF, eBody, eRate, map[string]string{
		"422": "code_invalid: unknown or taken back", "409": "code_used: already redeemed; code_expired: past its date; conflict: account not active"}),
		"Activation code from a reseller (12 symbols; spaces, dashes, case and Persian digits ignored). Limits: 10 per IP refilling 2/min, 5 per account refilling 1/min. The new period starts when the current one of the same plan ends."},
	"POST /v1/customer/wallet/buy": {"WalletBuy", "201", "WalletBought", merge(eAuth, eCSRF, eBody, eRate, map[string]string{
		"409": "insufficient_balance: the wallet balance is not enough"}),
		"Website only. Buys a plan with an approved price in the default currency from the wallet; the same request_id is charged once (a repeat answers 200 with already_done). Limit: 5 per account refilling 2/min."},
	"POST /v1/customer/deletion": {"PasswordOnly", "200", "DeletionScheduled", merge(eAuth, eCSRF, eBody, eRate, map[string]string{
		"401": "invalid_credentials: the current password is wrong", "409": "conflict: deletion already requested"}),
		"Deletion after deletion_grace_days (GET /v1/public/legal; default 14); other sessions end; cancellable."},
	"POST /v1/customer/deletion/cancel": {"", "204", "", merge(eAuth, eCSRF, map[string]string{"409": "conflict: no deletion is pending"}), ""},
	"GET /v1/public/legal":              {"", "200", "Legal", nil, ""},
	"GET /v1/public/pricing":            {"", "200", "PublicPricing", eRate, ""},
}

const customerSchemaYAML = `    Accepted:
      type: object
      description: The same answer whether or not the email has an account.
      required: [result]
      properties: {result: {type: string, enum: [accepted]}}
    Result:
      type: object
      required: [result]
      properties: {result: {type: string}}
    VerifyResult:
      type: object
      required: [result]
      properties: {result: {type: string, enum: [verified, email_changed]}}
    EmailOnly:
      type: object
      additionalProperties: false
      required: [email]
      properties: {email: {type: string, format: email, maxLength: 254}}
    Token:
      type: object
      additionalProperties: false
      required: [token]
      description: The single-use token from the emailed link (the part after "#t=").
      properties: {token: {type: string, minLength: 20}}
    CustomerSignup:
      type: object
      additionalProperties: false
      required: [email, password, accept_terms_version, accept_privacy_version]
      properties:
        email: {type: string, format: email, maxLength: 254}
        password: {type: string, minLength: 12, maxLength: 128, description: "12-128 characters (counted as Unicode code points)"}
        locale: {type: string, enum: [fa, en], default: fa}
        accept_terms_version: {type: string, description: "must equal terms_version of GET /v1/public/legal"}
        accept_privacy_version: {type: string, description: "must equal privacy_version of GET /v1/public/legal"}
        referral_code: {type: string, maxLength: 16, description: "optional reseller referral code"}
        client: {type: string, enum: [web, app]}
    CustomerLogin:
      type: object
      additionalProperties: false
      required: [email, password, client]
      properties:
        email: {type: string, format: email, maxLength: 254}
        password: {type: string, maxLength: 1024}
        client: {type: string, enum: [web, app]}
        installation_id:
          type: string
          format: uuid
          description: >-
            Required for client=app: a random UUID version 4 that the app creates once per installation and keeps.
            Never derived from hardware, IMEI, advertising ids or the phone pairing.
    Tokens:
      type: object
      required: [access_token, access_expires_in, refresh_token, refresh_expires_at, token_type]
      properties:
        access_token: {type: string, description: "opaque; send as Authorization: Bearer"}
        access_expires_in: {type: integer, description: "seconds (900)"}
        refresh_token: {type: string, description: "opaque; single use: every refresh returns a new one"}
        refresh_expires_at: {type: string, format: date-time}
        token_type: {type: string, enum: [Bearer]}
    CustomerLoginResult:
      type: object
      description: "client=app: tokens + account; client=web: csrf_token + account (and a cookie)."
      properties:
        tokens: {$ref: '#/components/schemas/Tokens'}
        csrf_token: {type: string}
        account: {$ref: '#/components/schemas/CustomerAccount'}
    RefreshRequest:
      type: object
      additionalProperties: false
      required: [refresh_token, installation_id]
      properties:
        refresh_token: {type: string}
        installation_id: {type: string, format: uuid}
    RefreshResult:
      type: object
      required: [tokens]
      properties: {tokens: {$ref: '#/components/schemas/Tokens'}}
    ResetFinish:
      type: object
      additionalProperties: false
      required: [token, password]
      properties:
        token: {type: string}
        password: {type: string, minLength: 12, maxLength: 128}
    PasswordChange:
      type: object
      additionalProperties: false
      required: [current_password, new_password]
      properties:
        current_password: {type: string}
        new_password: {type: string, minLength: 12, maxLength: 128}
    EmailChange:
      type: object
      additionalProperties: false
      required: [new_email, password]
      properties:
        new_email: {type: string, format: email}
        password: {type: string}
    PasswordOnly:
      type: object
      additionalProperties: false
      required: [password]
      properties: {password: {type: string}}
    Locale:
      type: object
      additionalProperties: false
      required: [locale]
      properties: {locale: {type: string, enum: [fa, en]}}
    CustomerAccount:
      type: object
      required: [id, email, locale, status, email_verified, created_at]
      properties:
        id: {type: string, format: uuid}
        email: {type: string}
        locale: {type: string, enum: [fa, en]}
        status: {type: string, enum: [ACTIVE, DELETION_REQUESTED, DELETED]}
        email_verified: {type: boolean}
        deletion_due_at: {type: [string, "null"], format: date-time}
        created_at: {type: string, format: date-time}
    CustomerSessionInfo:
      type: object
      required: [account, kind]
      properties:
        account: {$ref: '#/components/schemas/CustomerAccount'}
        kind: {type: string, enum: [web, app]}
        csrf_token: {type: string, description: "web only"}
    CustomerMe:
      type: object
      required: [account, entitled, entitlements, device_pairs, purchases, sessions, payment_provider_connected]
      properties:
        account: {$ref: '#/components/schemas/CustomerAccount'}
        entitled: {type: boolean, description: "an active licence exists now"}
        entitlements:
          type: array
          items:
            type: object
            properties:
              product_sku: {type: [string, "null"]}
              name_fa: {type: [string, "null"]}
              name_en: {type: [string, "null"]}
              source: {type: string, enum: [purchase, manual_adjustment]}
              starts_at: {type: string, format: date-time}
              ends_at: {type: [string, "null"], format: date-time, description: "null = no end"}
        device_pairs:
          type: array
          description: Sanitized compatibility facts only; no identifiers.
          items:
            type: object
            properties:
              gateway_os: {type: string}
              gateway_app_version: {type: string}
              companion_os: {type: string}
              companion_app_version: {type: string}
              compatibility: {type: string, enum: [COMPATIBLE, LIMITED, UNSUPPORTED, UNKNOWN]}
              assigned_at: {type: string, format: date-time}
        purchases:
          type: array
          items:
            type: object
            properties:
              product_sku: {type: string}
              amount_minor: {type: integer}
              currency: {type: string}
              occurred_at: {type: string, format: date-time}
              refunded: {type: boolean}
        sessions:
          type: array
          items:
            type: object
            properties:
              id: {type: string, format: uuid}
              kind: {type: string, enum: [web, app]}
              current: {type: boolean}
              created_at: {type: string, format: date-time}
              last_seen_at: {type: string, format: date-time}
              user_agent: {type: string}
        payment_provider_connected: {type: boolean}
    DeletionScheduled:
      type: object
      required: [deletion_due_at]
      properties: {deletion_due_at: {type: string, format: date-time}}
    Legal:
      type: object
      properties:
        terms_version: {type: string}
        privacy_version: {type: string}
        deletion_grace_days: {type: integer}
        attribution_window_days: {type: integer}
    PublicPricing:
      type: object
      properties:
        payment_provider_connected: {type: boolean}
        plans:
          type: array
          items:
            type: object
            properties:
              sku: {type: string}
              name_fa: {type: string}
              name_en: {type: string}
              kind: {type: string, enum: [subscription, term_pass, lifetime]}
              duration_days: {type: [integer, "null"]}
              trial_days: {type: [integer, "null"]}
              prices:
                type: array
                items:
                  type: object
                  properties:
                    region: {type: string}
                    currency: {type: string}
                    amount_minor: {type: integer}
                    status: {type: string, enum: [DRAFT, APPROVED]}
    CustomerWallet:
      type: object
      required: [wallet, entries, plans]
      properties:
        wallet:
          type: object
          properties:
            currency: {type: string}
            balance_minor: {type: integer}
        entries:
          type: object
          properties:
            items:
              type: array
              items:
                type: object
                properties:
                  id: {type: integer}
                  amount_minor: {type: integer}
                  balance_after: {type: integer}
                  currency: {type: string, enum: [IRT, USD]}
                  kind: {type: string, enum: [admin_credit, admin_debit, gift, plan_purchase]}
                  reference: {type: string}
                  reason: {type: string}
                  created_at: {type: string, format: date-time}
            total: {type: integer}
        wallets:
          type: array
          description: every wallet the customer has (IRT toman, USD dollars in cents)
          items:
            type: object
            properties:
              currency: {type: string, enum: [IRT, USD]}
              balance_minor: {type: integer}
        plans:
          type: array
          items:
            type: object
            properties:
              product_id: {type: string, format: uuid}
              sku: {type: string}
              name_fa: {type: string}
              name_en: {type: string}
              duration_days: {type: [integer, "null"]}
              prices:
                type: array
                items:
                  type: object
                  properties:
                    currency: {type: string, enum: [IRT, USD]}
                    price_minor: {type: integer}
    RedeemCode:
      type: object
      additionalProperties: false
      required: [code]
      properties: {code: {type: string, maxLength: 64}}
    LicenceAdded:
      type: object
      properties:
        product_sku: {type: string}
        product_name_fa: {type: string}
        product_name_en: {type: string}
        starts_at: {type: string, format: date-time}
        ends_at: {type: [string, "null"], format: date-time}
    WalletBuy:
      type: object
      additionalProperties: false
      required: [product_id, request_id]
      properties:
        product_id: {type: string, format: uuid}
        request_id: {type: string, format: uuid, description: "chosen once per purchase; a repeat answers 200 already_done without a second debit"}
        currency: {type: string, enum: [IRT, USD], description: "which wallet pays (default IRT)"}
    WalletBought:
      type: object
      properties:
        product_sku: {type: string}
        starts_at: {type: string, format: date-time}
        ends_at: {type: [string, "null"], format: date-time}
        balance_minor: {type: integer}
        currency: {type: string}
`
