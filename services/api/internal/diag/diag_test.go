package diag

import (
	"encoding/json"
	"testing"
)

func parse(t *testing.T, s string) map[string]json.RawMessage {
	t.Helper()
	var m map[string]json.RawMessage
	if err := json.Unmarshal([]byte(s), &m); err != nil {
		t.Fatal(err)
	}
	return m
}

func TestAccepts(t *testing.T) {
	out, err := Validate(parse(t, `{"gateway_os":"Android 15","companion_os":"iOS 26.1","link_state":"READY","reconnects_24h":3,"permission_sms_granted":true,"gateway_app_version":"0.4.12"}`))
	if err != nil {
		t.Fatal(err)
	}
	if out["link_state"] != "READY" || out["reconnects_24h"] != int64(3) {
		t.Fatalf("%v", out)
	}
}

func TestRefusesCommunicationDataShapes(t *testing.T) {
	for _, s := range []string{
		`{"sms_body":"hello"}`,
		`{"phone_number":"+10000000000"}`,
		`{"contacts":[]}`,
		`{"link_state":"READY; sms=hi"}`,
		`{"gateway_os":"Android 15 +1 555 0100"}`,
		`{"gateway_app_version":"1.0.0-free-text"}`,
		`{"reconnects_24h":"3"}`,
		`{"reconnects_24h":-1}`,
		`{"pairing_key":"AAAA"}`,
		`{}`,
	} {
		if _, err := Validate(parse(t, s)); err == nil {
			t.Fatalf("accepted %s", s)
		}
	}
}
