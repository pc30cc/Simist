#!/usr/bin/env python3
"""Golden vectors for the application message catalogue (packages/protocol/MESSAGES.md).

Same format and receiver as envelope-v1.json (EV1 + catalogue rules), produced by the
independent Python reference (gen_envelope_vectors.Receiver + catalogue_reference). Every case
declares its expected outcome; the generator fails unless the reference reproduces it and
unless every catalogue rule field has at least one rejecting vector. Synthetic data only:
phone numbers are in the fictional +1 555-01xx range, texts are made up, ids are counters.
Do not hand-edit the output.
"""
from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_envelope_vectors as ev  # noqa: E402

DEST = ev.ROOT / "packages/test-vectors/catalogue/catalogue-v1.json"
CAT = ev.cat.CAT
NUM = {f.name: f.number for f in ev.PROTO.body}

SIM_A = "51" * 8                       # synthetic opaque SIM reference (8 bytes)
SIM_B = "52" * 16                      # 16 bytes
CALL_1 = "c1" * 12
OP = bytes(range(0x10, 0x20))          # synthetic operation id
OFFER = "0f" * 16
PHONE_1 = "+15550100142"               # fictional range
PHONE_2 = "5550100199"
CURSOR = "c0de" * 4


def body(name: str, fields: dict) -> tuple[int, bytes]:
    return NUM[name], ev.encode_sf(ev.CATALOGUE_BODIES[name], fields)


# ------------------------------------------------------------------ valid bases (SF1-style dicts)

def sms(i=1, **kw):
    m = {"id": str(i), "thread_id": "7", "address": PHONE_1, "box": 1,
         "body": "Synthetic test message %d. پیام آزمایشی" % i, "timestamp_ms": str(1_700_000_000_000 + i),
         "read": False, "sim_ref": SIM_A, "operation_id": "", "segment_count": 1}
    m.update(kw)
    return m


def call(**kw):
    c = {"call_ref": CALL_1, "revision": "3", "direction": 1, "status": 2, "sim_ref": SIM_A,
         "number": PHONE_1, "presentation": 1, "supported_actions": [1, 2], "end_cause": 0,
         "started_ms": "1700000000000", "connected_ms": "0", "operation_id": "", "emergency": False}
    c.update(kw)
    return c


def contact(i=1, **kw):
    c = {"id": str(i), "display_name": "Synthetic Contact %d" % i, "organization": "Example Org",
         "phones": [{"number": "+1 (555) 010-0142", "type": 1, "label": ""},
                    {"number": PHONE_2, "type": 6, "label": "Satellite"}],
         "starred": True, "revision": "4", "stable_id": ("5c%02x" % i) * 8}
    c.update(kw)
    return c


def log_entry(i=1, **kw):
    e = {"id": str(i), "number": PHONE_1, "presentation": 1, "type": 3,
         "started_ms": str(1_700_000_000_000 + i), "duration_s": 0, "sim_ref": SIM_B, "is_new": True}
    e.update(kw)
    return e


def rng(a, b):
    return {"first": str(a), "last": str(b)}


G, C = ev.DIR_G2C, ev.DIR_C2G
BASES = {
    # name: (direction, fields, envelope extras)
    "l2cap_offer": (G, {"offer_id": OFFER, "psm": 0x81, "purpose": 1, "valid_for_ms": 10000}, {}),
    "l2cap_bind": (C, {"offer_id": OFFER, "purpose": 1}, {}),
    "l2cap_release": (G, {"offer_id": OFFER, "reason": 1}, {}),
    "operation_update": (G, {"operation_id": OP.hex(), "kind": 1, "state": 4, "revision": 3,
                             "sms_id": "42", "segment_count": 2, "segments_sent": 2}, {"operation_id": OP}),
    "status_request": (C, {}, {}),
    "sms_page": (G, {"messages": [sms(1), sms(2, box=2, read=True, operation_id=OP.hex(), segment_count=2)],
                     "next_cursor": CURSOR, "has_more": True}, {"correlation_id": ev.mid(500)}),
    "sms_event": (G, {"kind": 1, "message": sms(3), "event_seq": "11"}, {}),
    "sms_send": (C, {"sim_ref": SIM_A, "destination": PHONE_1, "body": "Synthetic outgoing text ✓",
                     "request_delivery_report": True}, {"operation_id": OP}),
    "sms_modify": (C, {"action": 1, "ids": ["1", "2", "9"]}, {"operation_id": OP}),
    "call_state": (G, call(), {}),
    "call_snapshot": (G, {"calls": [call(), call(call_ref="c2" * 8, status=6, supported_actions=[3, 5],
                                              direction=2, number=PHONE_2)]}, {}),
    "call_command": (C, {"call_ref": CALL_1, "action": 1, "expected_revision": "3"}, {"operation_id": OP}),
    "call_dial": (C, {"sim_ref": SIM_A, "number": PHONE_1}, {"operation_id": OP}),
    "missed_call": (G, {"call_ref": CALL_1, "number": PHONE_1, "presentation": 1, "sim_ref": SIM_A,
                        "started_ms": "1700000000000", "call_log_id": "77"}, {}),
    "sync_request": (C, {"dataset": 1, "cursor": CURSOR, "page_size": 50, "min_timestamp_ms": "1690000000000"}, {}),
    "reconcile_request": (C, {"dataset": 1, "window": rng(1, 1000), "held": [rng(1, 10), rng(12, 12), rng(900, 1000)]},
                          {}),
    "reconcile_result": (G, {"dataset": 1, "window": rng(1, 1000), "removed": [rng(5, 6)], "missing": [rng(11, 11)]},
                         {"correlation_id": ev.mid(501)}),
    "dataset_changed": (G, {"dataset": 3, "event_seq": "12"}, {}),
    "contacts_page": (G, {"contacts": [contact(1), contact(2, phones=[], organization="", stable_id="")],
                          "next_cursor": CURSOR, "has_more": False}, {"correlation_id": ev.mid(502)}),
    "call_log_page": (G, {"entries": [log_entry(1), log_entry(2, number="", presentation=2, type=1,
                                                           duration_s=61)],
                          "next_cursor": CURSOR, "has_more": False}, {"correlation_id": ev.mid(503)}),
    "ussd_request": (C, {"sim_ref": SIM_A, "code": "*1234#"}, {"operation_id": OP}),
    "ussd_response": (G, {"operation_id": OP.hex(), "text": "Synthetic balance: 10.00\n1. Option"}, {}),
    "ussd_session_ended": (G, {"operation_id": OP.hex(), "reason": 1}, {}),
    "synthetic_event": (G, {"seq": 3, "sent_session_ms": "61000"}, {}),
}
assert set(BASES) == set(ev.CATALOGUE_BODIES), set(ev.CATALOGUE_BODIES) ^ set(BASES)


def set_path(d: dict, path: str, value):
    """path like 'messages.0.address'; value None deletes (absent)."""
    keys = path.split(".")
    for k in keys[:-1]:
        d = d[int(k)] if isinstance(d, list) else d[k]
    last = keys[-1]
    if isinstance(d, list):
        d[int(last)] = value
    elif value is None:
        d.pop(last, None)
    else:
        d[last] = value


# (body, suffix, description, {path: value} or callable(fields), expected field, envelope overrides)
INVALID = [
    ("l2cap_offer", "offer-id-15", "15-byte offer id", {"offer_id": "0f" * 15}, "l2cap_offer.offer_id"),
    ("l2cap_offer", "psm-fixed", "Fixed PSM 0x25 is outside the LE dynamic range", {"psm": 0x25}, "l2cap_offer.psm"),
    ("l2cap_offer", "psm-256", "PSM 0x100", {"psm": 0x100}, "l2cap_offer.psm"),
    ("l2cap_offer", "purpose-unknown", "Unknown purpose 9 (binding enum)", {"purpose": 9}, "l2cap_offer.purpose"),
    ("l2cap_offer", "valid-zero", "valid_for_ms 0", {"valid_for_ms": 0}, "l2cap_offer.valid_for_ms"),
    ("l2cap_offer", "valid-long", "valid_for_ms over the cap", {"valid_for_ms": CAT["max_l2cap_offer_valid_ms"] + 1},
     "l2cap_offer.valid_for_ms"),
    ("l2cap_bind", "offer-id-empty", "Missing offer id", {"offer_id": ""}, "l2cap_bind.offer_id"),
    ("l2cap_bind", "purpose-unspecified", "Purpose 0", {"purpose": 0}, "l2cap_bind.purpose"),
    ("l2cap_release", "offer-id-17", "17-byte offer id", {"offer_id": "0f" * 17}, "l2cap_release.offer_id"),
    ("l2cap_release", "reason-unspecified", "Reason 0", {"reason": 0}, "l2cap_release.reason"),
    ("operation_update", "op-missing", "No operation id in the body", {"operation_id": ""},
     "operation_update.operation_id"),
    ("operation_update", "op-mismatch", "Body operation id differs from the envelope's",
     {"operation_id": "ee" * 16}, "operation_update.operation_id"),
    ("operation_update", "kind-unspecified", "Kind 0", {"kind": 0}, "operation_update.kind"),
    ("operation_update", "state-unspecified", "State 0", {"state": 0}, "operation_update.state"),
    ("operation_update", "revision-zero", "Revision 0", {"revision": 0}, "operation_update.revision"),
    ("operation_update", "failed-without-code", "FAILED needs an error code", {"state": 6},
     "operation_update.error_code"),
    ("operation_update", "refused-without-code", "REFUSED needs an error code", {"state": 8},
     "operation_update.error_code"),
    ("operation_update", "accepted-with-code", "ACCEPTED carries no error code", {"state": 1, "error_code": 7},
     "operation_update.error_code"),
    ("operation_update", "call-ref-7", "7-byte call ref", {"call_ref": "aa" * 7}, "operation_update.call_ref"),
    ("operation_update", "segments-256", "segment_count over max", {"segment_count": 256},
     "operation_update.segment_count"),
    ("operation_update", "segments-sent-over", "More sent than segments", {"segments_sent": 3},
     "operation_update.segments"),
    ("operation_update", "segments-sum-over", "sent + failed over segments", {"segments_failed": 1},
     "operation_update.segments"),
    ("sms_page", "uncorrelated", "A page answers a request: correlation id required", {}, "sms_page.correlation_id",
     {"correlation_id": b""}),
    ("sms_page", "too-many", "51 messages (oversize page)", lambda f: f.update(messages=[sms(i) for i in range(1, 52)]),
     "sms_page.messages"),
    ("sms_page", "id-zero", "Message id 0", {"messages.0.id": "0"}, "sms_page.messages.id"),
    ("sms_page", "id-duplicate", "Same id twice", {"messages.1.id": "1"}, "sms_page.messages.id"),
    ("sms_page", "address-long", "65-char address", {"messages.0.address": "A" * 65}, "sms_page.messages.address"),
    ("sms_page", "address-control", "Newline in address", {"messages.0.address": "AB\nC"},
     "sms_page.messages.address"),
    ("sms_page", "box-unspecified", "Box 0", {"messages.0.box": 0}, "sms_page.messages.box"),
    ("sms_page", "body-long", "Body one code point over max",
     {"messages.0.body": "\U0001F600" * (CAT["max_sms_body_chars"] + 1)}, "sms_page.messages.body"),
    ("sms_page", "body-nul", "NUL in body", {"messages.0.body": "a\x00b"}, "sms_page.messages.body"),
    ("sms_page", "timestamp-zero", "Timestamp 0", {"messages.0.timestamp_ms": "0"}, "sms_page.messages.timestamp_ms"),
    ("sms_page", "sim-ref-7", "7-byte SIM ref", {"messages.0.sim_ref": "51" * 7}, "sms_page.messages.sim_ref"),
    ("sms_page", "op-id-8", "8-byte operation id", {"messages.0.operation_id": "ab" * 8},
     "sms_page.messages.operation_id"),
    ("sms_page", "segments-256", "256 segments", {"messages.0.segment_count": 256}, "sms_page.messages.segment_count"),
    ("sms_page", "cursor-empty", "next_cursor is required (bad cursor)", {"next_cursor": ""}, "sms_page.next_cursor"),
    ("sms_page", "cursor-65", "65-byte next_cursor (bad cursor)", {"next_cursor": "c0" * 65}, "sms_page.next_cursor"),
    ("sms_event", "kind-unknown", "Unknown event kind 4 (binding enum)", {"kind": 4}, "sms_event.kind"),
    ("sms_event", "message-missing", "RECEIVED without a message (missing required)", {"message": None},
     "sms_event.message"),
    ("sms_event", "message-invalid", "RECEIVED with box 0", {"message.box": 0}, "sms_event.message.box"),
    ("sms_event", "received-with-removed-id", "removed_id only with REMOVED", {"removed_id": "3"},
     "sms_event.removed_id"),
    ("sms_event", "removed-with-message", "REMOVED carries no message", {"kind": 3, "removed_id": "3"},
     "sms_event.message"),
    ("sms_event", "removed-without-id", "REMOVED needs removed_id", {"kind": 3, "message": None},
     "sms_event.removed_id"),
    ("sms_event", "seq-zero", "event_seq 0", {"event_seq": "0"}, "sms_event.event_seq"),
    ("sms_send", "no-operation-id", "Sensitive command without operation id (missing required)", {},
     "sms_send.operation_id", {"operation_id": b""}),
    ("sms_send", "sim-ref-empty", "No SIM selected", {"sim_ref": ""}, "sms_send.sim_ref"),
    ("sms_send", "destination-alpha", "Alphanumeric destination", {"destination": "EXAMPLE"},
     "sms_send.destination"),
    ("sms_send", "destination-21", "21 digits", {"destination": "+" + "5" * 21}, "sms_send.destination"),
    ("sms_send", "destination-space", "Formatted number with a space", {"destination": "+1 5550100142"},
     "sms_send.destination"),
    ("sms_send", "body-empty", "Empty body", {"body": ""}, "sms_send.body"),
    ("sms_send", "body-long", "Body one over max", {"body": "x" * (CAT["max_sms_body_chars"] + 1)}, "sms_send.body"),
    ("sms_modify", "no-operation-id", "Without operation id", {}, "sms_modify.operation_id", {"operation_id": b""}),
    ("sms_modify", "action-unknown", "Unknown action 3 must never map to another action", {"action": 3},
     "sms_modify.action"),
    ("sms_modify", "action-unspecified", "Action 0", {"action": 0}, "sms_modify.action"),
    ("sms_modify", "ids-empty", "No ids", {"ids": []}, "sms_modify.ids"),
    ("sms_modify", "ids-101", "101 ids", {"ids": [str(i) for i in range(1, 102)]}, "sms_modify.ids"),
    ("sms_modify", "ids-duplicate", "Duplicate id", {"ids": ["1", "1"]}, "sms_modify.ids"),
    ("sms_modify", "ids-zero", "Id 0", {"ids": ["0"]}, "sms_modify.ids"),
    ("call_state", "call-ref-empty", "Missing call ref", {"call_ref": ""}, "call_state.call_ref"),
    ("call_state", "revision-zero", "Revision 0", {"revision": "0"}, "call_state.revision"),
    ("call_state", "direction-unspecified", "Direction 0", {"direction": 0}, "call_state.direction"),
    ("call_state", "status-unspecified", "Status 0", {"status": 0}, "call_state.status"),
    ("call_state", "sim-ref-17", "17-byte SIM ref", {"sim_ref": "51" * 17}, "call_state.sim_ref"),
    ("call_state", "number-letters", "Letters in an observed number", {"number": "+1555CALLME"}, "call_state.number"),
    ("call_state", "number-41", "41 chars", {"number": "5" * 41}, "call_state.number"),
    ("call_state", "presentation-unspecified", "Presentation 0", {"presentation": 0}, "call_state.presentation"),
    ("call_state", "restricted-with-number", "A withheld number must not be carried", {"presentation": 2},
     "call_state.number"),
    ("call_state", "actions-9", "9 supported actions", {"supported_actions": [1, 2, 3, 4, 5, 6, 7, 8, 9]},
     "call_state.supported_actions"),
    ("call_state", "actions-duplicate", "Duplicate action", {"supported_actions": [1, 1]},
     "call_state.supported_actions"),
    ("call_state", "actions-zero", "Action 0", {"supported_actions": [0]}, "call_state.supported_actions"),
    ("call_state", "ended-without-cause", "ENDED needs a cause", {"status": 8, "supported_actions": []},
     "call_state.end_cause"),
    ("call_state", "active-with-cause", "A cause only with ENDED", {"status": 5, "end_cause": 2},
     "call_state.end_cause"),
    ("call_state", "op-id-15", "15-byte operation id", {"operation_id": "ab" * 15}, "call_state.operation_id"),
    ("call_state", "emergency-with-actions", "An emergency call offers no remote actions", {"emergency": True},
     "call_state.emergency"),
    ("call_snapshot", "calls-5", "5 calls", lambda f: f.update(calls=[call(call_ref="%02x" % i * 8) for i in range(5)]),
     "call_snapshot.calls"),
    ("call_snapshot", "call-ref-duplicate", "Two calls with one ref", {"calls.1.call_ref": CALL_1},
     "call_snapshot.calls.call_ref"),
    ("call_snapshot", "element-invalid", "Second call has status 0", {"calls.1.status": 0},
     "call_snapshot.calls.status"),
    ("call_command", "no-operation-id", "Without operation id", {}, "call_command.operation_id", {"operation_id": b""}),
    ("call_command", "call-ref-7", "7-byte call ref", {"call_ref": "c1" * 7}, "call_command.call_ref"),
    ("call_command", "action-unknown", "Unknown action 7 (e.g. a newer MUTE) must not execute", {"action": 7},
     "call_command.action"),
    ("call_command", "action-unspecified", "Action 0", {"action": 0}, "call_command.action"),
    ("call_command", "dtmf-empty", "DTMF without digits", {"action": 6}, "call_command.dtmf_digits"),
    ("call_command", "dtmf-bad-char", "DTMF digit 'E'", {"action": 6, "dtmf_digits": "12E"}, "call_command.dtmf_digits"),
    ("call_command", "dtmf-33", "33 DTMF digits", {"action": 6, "dtmf_digits": "1" * 33}, "call_command.dtmf_digits"),
    ("call_command", "digits-without-dtmf", "Digits with ANSWER", {"dtmf_digits": "1"}, "call_command.dtmf_digits"),
    ("call_dial", "no-operation-id", "Without operation id", {}, "call_dial.operation_id", {"operation_id": b""}),
    ("call_dial", "sim-ref-empty", "No SIM selected", {"sim_ref": ""}, "call_dial.sim_ref"),
    ("call_dial", "mmi-code", "MMI/USSD string is not dialable here", {"number": "*1234#"}, "call_dial.number"),
    ("call_dial", "number-empty", "Empty number", {"number": ""}, "call_dial.number"),
    ("call_dial", "number-pause", "Pause characters (use DTMF)", {"number": "5550100142,1"}, "call_dial.number"),
    ("missed_call", "call-ref-empty", "Missing call ref", {"call_ref": ""}, "missed_call.call_ref"),
    ("missed_call", "number-letters", "Letters", {"number": "ABC"}, "missed_call.number"),
    ("missed_call", "presentation-unspecified", "Presentation 0", {"presentation": 0}, "missed_call.presentation"),
    ("missed_call", "unknown-with-number", "Number with UNKNOWN presentation", {"presentation": 3},
     "missed_call.number"),
    ("missed_call", "sim-ref-7", "7-byte SIM ref", {"sim_ref": "51" * 7}, "missed_call.sim_ref"),
    ("missed_call", "started-zero", "started_ms 0", {"started_ms": "0"}, "missed_call.started_ms"),
    ("sync_request", "dataset-unknown", "Unknown dataset 4 (binding enum)", {"dataset": 4}, "sync_request.dataset"),
    ("sync_request", "dataset-unspecified", "Dataset 0", {"dataset": 0}, "sync_request.dataset"),
    ("sync_request", "cursor-65", "65-byte cursor (bad cursor)", {"cursor": "c0" * 65}, "sync_request.cursor"),
    ("sync_request", "page-size-zero", "page_size 0", {"page_size": 0}, "sync_request.page_size"),
    ("sync_request", "page-size-51", "page_size over max (oversize)", {"page_size": 51}, "sync_request.page_size"),
    ("sync_request", "fetch-with-cursor", "Cursor and fetch_ids together", {"fetch_ids": [rng(1, 2)]},
     "sync_request.fetch_ids"),
    ("sync_request", "fetch-inverted", "Range first > last", {"cursor": "", "fetch_ids": [rng(5, 4)]},
     "sync_request.fetch_ids"),
    ("sync_request", "fetch-zero", "Range from 0", {"cursor": "", "fetch_ids": [rng(0, 4)]}, "sync_request.fetch_ids"),
    ("sync_request", "fetch-unsorted", "Ranges not ascending", {"cursor": "", "fetch_ids": [rng(5, 6), rng(1, 2)]},
     "sync_request.fetch_ids"),
    ("sync_request", "fetch-overlap", "Overlapping ranges", {"cursor": "", "fetch_ids": [rng(1, 6), rng(6, 9)]},
     "sync_request.fetch_ids"),
    ("sync_request", "fetch-257", "257 ranges",
     {"cursor": "", "fetch_ids": [rng(2 * i + 1, 2 * i + 1) for i in range(CAT["max_id_ranges"] + 1)]},
     "sync_request.fetch_ids"),
    ("reconcile_request", "dataset-unknown", "Dataset 9", {"dataset": 9}, "reconcile_request.dataset"),
    ("reconcile_request", "window-missing", "No window (missing required)", {"window": None},
     "reconcile_request.window"),
    ("reconcile_request", "window-inverted", "Window first > last", {"window": rng(10, 9)}, "reconcile_request.window"),
    ("reconcile_request", "held-outside", "Held range outside the window", {"held": [rng(1, 1001)]},
     "reconcile_request.held"),
    ("reconcile_result", "uncorrelated", "Correlation id required", {}, "reconcile_result.correlation_id",
     {"correlation_id": b""}),
    ("reconcile_result", "dataset-unspecified", "Dataset 0", {"dataset": 0}, "reconcile_result.dataset"),
    ("reconcile_result", "window-missing", "No window", {"window": None}, "reconcile_result.window"),
    ("reconcile_result", "removed-outside", "Removed range outside the window", {"removed": [rng(1000, 1001)]},
     "reconcile_result.removed"),
    ("reconcile_result", "missing-unsorted", "Missing ranges not ascending", {"missing": [rng(9, 9), rng(3, 3)]},
     "reconcile_result.missing"),
    ("dataset_changed", "dataset-unspecified", "Dataset 0", {"dataset": 0}, "dataset_changed.dataset"),
    ("dataset_changed", "seq-zero", "event_seq 0", {"event_seq": "0"}, "dataset_changed.event_seq"),
    ("contacts_page", "uncorrelated", "Correlation id required", {}, "contacts_page.correlation_id",
     {"correlation_id": b""}),
    ("contacts_page", "too-many", "51 contacts",
     lambda f: f.update(contacts=[contact(i, phones=[]) for i in range(1, 52)]), "contacts_page.contacts"),
    ("contacts_page", "id-duplicate", "Duplicate id", {"contacts.1.id": "1"}, "contacts_page.contacts.id"),
    ("contacts_page", "name-long", "129-char name", {"contacts.0.display_name": "ن" * 129},
     "contacts_page.contacts.display_name"),
    ("contacts_page", "name-control", "Control character in name", {"contacts.0.display_name": "A\u0085B"},
     "contacts_page.contacts.display_name"),
    ("contacts_page", "org-long", "129-char organization", {"contacts.0.organization": "o" * 129},
     "contacts_page.contacts.organization"),
    ("contacts_page", "phones-17", "17 phones",
     lambda f: f["contacts"][0].update(phones=[{"number": PHONE_2, "type": 1, "label": ""}] * 17),
     "contacts_page.contacts.phones"),
    ("contacts_page", "phone-empty", "Empty phone number", {"contacts.0.phones.0.number": ""},
     "contacts_page.contacts.phones.number"),
    ("contacts_page", "phone-letters", "Letters in a stored number", {"contacts.0.phones.0.number": "555-CALL"},
     "contacts_page.contacts.phones.number"),
    ("contacts_page", "phone-type-unspecified", "Phone type 0", {"contacts.0.phones.0.type": 0},
     "contacts_page.contacts.phones.type"),
    ("contacts_page", "label-without-custom", "Label with type MOBILE", {"contacts.0.phones.0.label": "Car"},
     "contacts_page.contacts.phones.label"),
    ("contacts_page", "label-long", "33-char label", {"contacts.0.phones.1.label": "L" * 33},
     "contacts_page.contacts.phones.label"),
    ("contacts_page", "stable-id-short", "15-byte stable_id", {"contacts.0.stable_id": "5c" * 15},
     "contacts_page.contacts.stable_id"),
    ("contacts_page", "stable-id-long", "17-byte stable_id", {"contacts.0.stable_id": "5c" * 17},
     "contacts_page.contacts.stable_id"),
    ("contacts_page", "stable-id-duplicate", "Two contacts with one stable_id",
     {"contacts.1.stable_id": "5c01" * 8}, "contacts_page.contacts.stable_id"),
    ("contacts_page", "cursor-empty", "next_cursor required", {"next_cursor": ""}, "contacts_page.next_cursor"),
    ("call_log_page", "uncorrelated", "Correlation id required", {}, "call_log_page.correlation_id",
     {"correlation_id": b""}),
    ("call_log_page", "too-many", "51 entries", lambda f: f.update(entries=[log_entry(i) for i in range(1, 52)]),
     "call_log_page.entries"),
    ("call_log_page", "id-zero", "Id 0", {"entries.0.id": "0"}, "call_log_page.entries.id"),
    ("call_log_page", "number-letters", "Letters", {"entries.0.number": "x"}, "call_log_page.entries.number"),
    ("call_log_page", "presentation-unspecified", "Presentation 0", {"entries.0.presentation": 0},
     "call_log_page.entries.presentation"),
    ("call_log_page", "restricted-with-number", "Number with RESTRICTED", {"entries.0.presentation": 2},
     "call_log_page.entries.number"),
    ("call_log_page", "type-unspecified", "Type 0", {"entries.0.type": 0}, "call_log_page.entries.type"),
    ("call_log_page", "started-zero", "started_ms 0", {"entries.0.started_ms": "0"}, "call_log_page.entries.started_ms"),
    ("call_log_page", "sim-ref-9-ok-17-bad", "17-byte SIM ref", {"entries.0.sim_ref": "52" * 17},
     "call_log_page.entries.sim_ref"),
    ("call_log_page", "cursor-65", "65-byte next_cursor (bad cursor)", {"next_cursor": "c0" * 65},
     "call_log_page.next_cursor"),
    ("ussd_request", "no-operation-id", "Without operation id", {}, "ussd_request.operation_id", {"operation_id": b""}),
    ("ussd_request", "sim-ref-empty", "No SIM selected", {"sim_ref": ""}, "ussd_request.sim_ref"),
    ("ussd_request", "code-no-hash", "Code must end with #", {"code": "*1234"}, "ussd_request.code"),
    ("ussd_request", "code-plain-number", "A phone number is not a USSD code", {"code": PHONE_2},
     "ussd_request.code"),
    ("ussd_request", "code-33", "33 chars", {"code": "*" + "1" * 31 + "#"}, "ussd_request.code"),
    ("ussd_request", "code-short", "'*#' has no digits", {"code": "*#"}, "ussd_request.code"),
    ("ussd_response", "op-missing", "Missing operation id", {"operation_id": ""}, "ussd_response.operation_id"),
    ("ussd_response", "text-long", "513 chars", {"text": "t" * 513}, "ussd_response.text"),
    ("ussd_response", "text-control", "ESC in text", {"text": "a\x1bb"}, "ussd_response.text"),
    ("ussd_session_ended", "op-8", "8-byte operation id", {"operation_id": "ab" * 8},
     "ussd_session_ended.operation_id"),
    ("ussd_session_ended", "reason-unspecified", "Reason 0", {"reason": 0}, "ussd_session_ended.reason"),
    ("synthetic_event", "seq-zero", "Sequence 0 (debug test event)", {"seq": 0}, "synthetic_event.seq"),
]

ACCEPT_VARIANTS = [
    # (body, suffix, description, overrides, envelope overrides)
    ("l2cap_offer", "psm-bounds", "PSM 0x80 and the longest validity", {"psm": 0x80, "valid_for_ms": 30000}, {}),
    ("l2cap_bind", "on-bulk", "Bind may arrive on the channel it binds", {"purpose": 1}, {"channel": ev.CH_BULK}),
    ("l2cap_release", "from-companion", "Release in either direction", {"reason": 3}, {"direction": C}),
    ("operation_update", "refused-role", "REFUSED with ROLE_REQUIRED, no envelope operation id",
     {"kind": 3, "state": 8, "error_code": 2, "segment_count": 0, "segments_sent": 0, "sms_id": "0"},
     {"operation_id": b""}),
    ("operation_update", "unknown-state", "Unknown state 99 accepted (handler: OUTCOME_UNKNOWN), any error code",
     {"state": 99, "error_code": 7}, {}),
    ("operation_update", "outcome-unknown", "OUTCOME_UNKNOWN with code OUTCOME_UNKNOWN",
     {"state": 7, "error_code": 7, "duplicate": True}, {}),
    ("operation_update", "dial-observed", "CALL_DIAL completed with the observed call ref",
     {"kind": 4, "state": 3, "call_ref": CALL_1, "sms_id": "0", "segment_count": 0, "segments_sent": 0}, {}),
    ("sms_page", "empty-last", "Empty last page still returns a resume cursor",
     {"messages": [], "has_more": False, "next_cursor": "01"}, {}),
    ("sms_page", "max-items", "50 messages, max cursor", lambda f: f.update(
        messages=[sms(i) for i in range(1, 51)], next_cursor="c0" * 64), {}),
    ("sms_page", "on-bulk", "Pages may use the bulk channel", {}, {"channel": ev.CH_BULK}),
    ("sms_page", "alphanumeric-sender", "Alphanumeric sender id, 4000 code points of Persian and emoji, box unknown 9",
     {"messages.0.address": "EXAMPLEBANK", "messages.0.box": 9,
      "messages.0.body": ("سلام \U0001F44B\n" * 500)[:CAT["max_sms_body_chars"]]}, {}),
    ("sms_event", "removed", "REMOVED with an id", {"kind": 3, "message": None, "removed_id": "3"}, {}),
    ("sms_event", "changed", "CHANGED (read on the phone)", {"kind": 2, "message.read": True}, {}),
    ("sms_send", "short-code", "Short code destination, max body",
     {"destination": "12345", "body": "y" * CAT["max_sms_body_chars"], "sim_ref": SIM_B}, {}),
    ("sms_modify", "delete-max", "DELETE with 100 ids", {"action": 2, "ids": [str(i) for i in range(1, 101)]}, {}),
    ("call_state", "ended", "ENDED with a cause and no actions", {"status": 8, "end_cause": 3, "supported_actions": []}, {}),
    ("call_state", "withheld", "Withheld number: empty number, RESTRICTED", {"number": "", "presentation": 2}, {}),
    ("call_state", "unknown-status", "Unknown status 42 with a cause: accepted, shown as unknown",
     {"status": 42, "end_cause": 1, "supported_actions": [77]}, {}),
    ("call_state", "emergency", "Emergency call without actions", {"emergency": True, "supported_actions": []}, {}),
    ("call_snapshot", "empty", "No calls", {"calls": []}, {}),
    ("call_command", "dtmf", "DTMF with all digit classes", {"action": 6, "dtmf_digits": "0123456789*#ABCD"}, {}),
    ("call_command", "end", "END without expected revision", {"action": 3, "expected_revision": "0"}, {}),
    ("call_dial", "national", "National number, 20 digits", {"number": "5" * 20, "sim_ref": SIM_B}, {}),
    ("missed_call", "private", "Private caller", {"number": "", "presentation": 2, "call_log_id": "0"}, {}),
    ("sync_request", "fetch", "Explicit fetch by ids", {"cursor": "", "dataset": 2, "page_size": 1,
                                                      "fetch_ids": [rng(1, 1), rng(3, 9)]}, {}),
    ("sync_request", "from-start", "Empty cursor = from the start, contacts", {"cursor": "", "dataset": 3,
                                                                             "min_timestamp_ms": "0"}, {}),
    ("reconcile_request", "nothing-held", "Window with no held ids", {"held": [], "dataset": 2}, {}),
    ("reconcile_result", "on-bulk", "Result on bulk, nothing to change", {"removed": [], "missing": []},
     {"channel": ev.CH_BULK}),
    ("dataset_changed", "unknown-dataset", "Unknown dataset 9 accepted (handler ignores)", {"dataset": 9}, {}),
    ("contacts_page", "unicode", "Persian name, no phones, custom label",
     {"contacts.0.display_name": "مخاطب آزمایشی", "contacts.0.phones.1.label": "ماهواره"}, {}),
    ("contacts_page", "no-stable-ids", "Two contacts without stable_id (a gateway built before it): no duplicate",
     {"contacts.0.stable_id": "", "contacts.0.revision": "0"}, {}),
    ("contacts_page", "distinct-stable-ids", "Two contacts with different stable_ids in one page",
     {"contacts.1.stable_id": "5c02" * 8}, {}),
    ("call_log_page", "unknown-type", "Unknown type 12 accepted", {"entries.0.type": 12}, {}),
    ("ussd_request", "hash-code", "Code starting with #", {"code": "#31#"}, {}),
    ("ussd_response", "empty-text", "Empty response text", {"text": ""}, {}),
    ("ussd_session_ended", "unknown-reason", "Unknown reason 9 accepted", {"reason": 9}, {}),
]


def build(name, overrides, env_over):
    direction, fields, env = BASES[name]
    f = copy.deepcopy(fields)
    if callable(overrides):
        overrides(f)
    else:
        for path, v in overrides.items():
            set_path(f, path, v)
    kw = dict(direction=direction, minor=CAT["protocol_minor"])
    kw.update(env)
    kw.update(env_over)
    return ev.envelope(body=body(name, f), **kw)


def receiver_role(direction: int) -> int:
    return ev.ROLE_COMPANION if direction == G else ev.ROLE_GATEWAY


def build_cases() -> list[dict]:
    cases: list[dict] = []

    def one(name, description, payload, expect, local_role, arrival=ev.CH_CONTROL):
        cases.append({"name": name, "description": description, "local_role": ev.ROLE_NAMES[local_role],
                      "session_id_hex": ev.SID.hex(), "initial_last_sequence": "0",
                      "steps": [{"arrival_channel": arrival, "payload_hex": payload.hex(), "expect": expect}]})

    for name, (direction, _, _) in BASES.items():
        one(f"acc-{name}", f"Valid {name}", build(name, {}, {}), ev.ACCEPT(name), receiver_role(direction))
    for name, suffix, desc, over, env_over in ACCEPT_VARIANTS:
        direction = env_over.get("direction", BASES[name][0])
        one(f"acc-{name}-{suffix}", desc, build(name, over, env_over), ev.ACCEPT(name), receiver_role(direction),
            arrival=env_over.get("channel", ev.CH_CONTROL))
    for row in INVALID:
        name, suffix, desc, over, field = row[:5]
        env_over = row[5] if len(row) > 5 else {}
        one(f"inv-{name}-{suffix}", desc, build(name, over, env_over), ev.MESSAGE("INVALID_BODY", field),
            receiver_role(BASES[name][0]))

    # ---- admission (MESSAGES.md §2): minor, direction, channel ----
    one("msg-catalogue-at-minor-0", "A catalogue body in an envelope of minor 0 is not admitted",
        build("sms_event", {}, {"minor": 0}), ev.MESSAGE("BODY_NOT_ALLOWED"), ev.ROLE_COMPANION)
    one("msg-sms-send-at-companion", "sms_send flows companion->gateway only",
        build("sms_send", {}, {"direction": G}), ev.MESSAGE("BODY_NOT_ALLOWED"), ev.ROLE_COMPANION)
    one("msg-call-state-at-gateway", "call_state flows gateway->companion only",
        build("call_state", {}, {"direction": C}), ev.MESSAGE("BODY_NOT_ALLOWED"), ev.ROLE_GATEWAY)
    one("msg-call-command-on-bulk", "Commands are control-only",
        build("call_command", {}, {"channel": ev.CH_BULK}), ev.MESSAGE("BODY_NOT_ALLOWED"), ev.ROLE_GATEWAY,
        arrival=ev.CH_BULK)
    one("msg-sms-page-on-media", "Pages are not admitted on the media channel",
        build("sms_page", {}, {"channel": ev.CH_MEDIA}), ev.MESSAGE("BODY_NOT_ALLOWED"), ev.ROLE_COMPANION,
        arrival=ev.CH_MEDIA)
    one("msg-status-request-from-gateway", "status_request flows companion->gateway only",
        build("status_request", {}, {"direction": G}), ev.MESSAGE("BODY_NOT_ALLOWED"), ev.ROLE_COMPANION)
    one("acc-catalogue-at-minor-9", "A later minor still admits the catalogue",
        build("dataset_changed", {}, {"minor": 9}), ev.ACCEPT("dataset_changed"), ev.ROLE_COMPANION)
    # ---- oversize: a full page that does not fit the logical payload limit is fatal (EV1 step 1) ----
    big = build("sms_page", lambda f: f.update(messages=[sms(i, body="\U0001F600" * CAT["max_sms_body_chars"])
                                                         for i in range(1, 6)]), {})
    assert len(big) > ev.LIM["max_logical_payload_bytes"]
    one("rej-sms-page-over-payload-limit", "5 messages of 4000 emoji exceed 64 KiB: senders must split pages",
        big, ev.FATAL("PAYLOAD_TOO_LARGE"), ev.ROLE_COMPANION)
    # ---- wire forms: unpacked repeated varints decode like packed ones ----
    packed = build("sms_modify", {}, {})
    _, fields, env = BASES["sms_modify"]
    unpacked_body = ev.f_varint(1, fields["action"]) + b"".join(ev.f_varint(2, int(i)) for i in fields["ids"])
    unpacked = ev.envelope(body=(NUM["sms_modify"], unpacked_body), direction=C, minor=1, **env)
    assert ev.hand_decode_semantic(unpacked) == ev.hand_decode_semantic(packed)
    one("wire-sms-modify-unpacked-ids", "Repeated uint64 ids encoded unpacked (valid proto3 input)", unpacked,
        ev.ACCEPT("sms_modify"), ev.ROLE_GATEWAY)
    # ---- device_status minor-1 fields (EV1 body extended additively) ----
    def ds(sims=None, roles=(), features=(), revision=0):
        out = b"".join(ev.f_msg(3, s) for s in (sims or [])) + (
            ev.f_bytes(4, b"".join(ev.varint(r) for r in roles)) if roles else b"") + (
            ev.f_bytes(5, b"".join(ev.varint(x) for x in features)) if features else b"") + ev.f_varint(6, revision)
        return (50, ev.f_varint(1, 80, present=True) + ev.f_varint(2, 1, present=True) + out)

    def sim(ref=bytes.fromhex(SIM_A), slot=None, carrier="", signal=None, roaming=False, dv=False, dsm=False):
        return (ev.sim(ref, "SIM 1", 1) + (ev.f_varint(4, slot, present=True) if slot is not None else b"")
                + ev.f_bytes(5, carrier) + (ev.f_varint(6, signal, present=True) if signal is not None else b"")
                + ev.f_varint(7, int(roaming)) + ev.f_varint(8, int(dv)) + ev.f_varint(9, int(dsm)))

    g = dict(direction=G)
    one("acc-device-status-minor-1", "Slot 0, carrier, signal 0 present, roles, features, revision",
        ev.envelope(**g, minor=1, body=ds([sim(slot=0, carrier="Example Carrier", signal=0, roaming=True, dv=True),
                                           sim(bytes.fromhex(SIM_B), slot=3, carrier="ب" * 64, signal=4, dsm=True)],
                                          roles=[1, 2], features=list(range(1, 12)), revision=7)),
        ev.ACCEPT("device_status"), ev.ROLE_COMPANION)
    one("acc-device-status-unknown-role-feature", "Unknown role 9 and feature 40 accepted (handler ignores)",
        ev.envelope(**g, minor=1, body=ds([sim()], roles=[9], features=[40])), ev.ACCEPT("device_status"),
        ev.ROLE_COMPANION)
    for suffix, b, field in [
        ("slot-4", ds([sim(slot=4)]), "device_status.sims.slot_index"),
        ("carrier-65", ds([sim(carrier="c" * 65)]), "device_status.sims.carrier_name"),
        ("carrier-control", ds([sim(carrier="a\tb")]), "device_status.sims.carrier_name"),
        ("signal-5", ds([sim(signal=5)]), "device_status.sims.signal_level"),
        ("roles-5", ds(roles=[1, 2, 3, 4, 5]), "device_status.roles_held"),
        ("roles-duplicate", ds(roles=[1, 1]), "device_status.roles_held"),
        ("roles-zero", ds(roles=[0]), "device_status.roles_held"),
        ("features-33", ds(features=list(range(1, 34))), "device_status.features"),
        ("features-duplicate", ds(features=[3, 3]), "device_status.features"),
    ]:
        one(f"inv-device-status-{suffix}", f"device_status minor-1 rule: {field}",
            ev.envelope(**g, minor=1, body=b), ev.MESSAGE("INVALID_BODY", field), ev.ROLE_COMPANION)
    return cases


def main() -> int:
    cases = build_cases()
    names = [c["name"] for c in cases]
    assert len(names) == len(set(names)), "duplicate case names"
    roles = {v: k for k, v in ev.ROLE_NAMES.items()}
    for c in cases:
        r = ev.Receiver(roles[c["local_role"]], bytes.fromhex(c["session_id_hex"]), int(c["initial_last_sequence"]))
        for i, s in enumerate(c["steps"]):
            payload = bytes.fromhex(s["payload_hex"])
            got = r.accept(s["arrival_channel"], payload)
            if got != s["expect"]:
                print(f"SELF-CHECK FAILED: {c['name']} step {i}: got {got}, want {s['expect']}", file=sys.stderr)
                return 1
            if got["outcome"] == "ACCEPT":
                s["expect"]["decoded"] = ev.hand_decode_semantic(payload)
    # Coverage: every catalogue body is accepted at least once, and every rule field named in
    # catalogue_reference.py has a rejecting vector.
    accepted = {s["expect"]["body"] for c in cases for s in c["steps"] if s["expect"]["outcome"] == "ACCEPT"}
    missing_bodies = set(ev.CATALOGUE_BODIES) - accepted
    import re
    src = (Path(__file__).resolve().parent / "catalogue_reference.py").read_text()
    literal = set(re.findall(r'"([a-z0-9_]+(?:\.[a-z0-9_]+)+)"', src))
    sms_fields = ("id", "address", "box", "body", "timestamp_ms", "sim_ref", "operation_id", "segment_count")
    call_fields = ("call_ref", "revision", "direction", "status", "sim_ref", "number", "presentation",
                   "supported_actions", "end_cause", "operation_id", "emergency")
    # Shared element rules are covered under their primary prefix, plus spot checks under the others.
    expected = {f for f in literal if f.split(".")[0] in ev.CATALOGUE_BODIES or f.startswith("device_status.")
                and f.split(".")[1] in ("sims", "roles_held", "features") and f not in
                {"device_status.sims", "device_status.sims.sim_ref", "device_status.sims.user_label",
                 "device_status.sims.service_state"}}
    expected |= {f"sms_page.messages.{f}" for f in sms_fields} | {f"call_state.{f}" for f in call_fields}
    expected |= {"sms_event.message.box", "call_snapshot.calls.call_ref", "call_snapshot.calls.status"}
    expected |= {f"{p}.{f}" for p in ("missed_call", "call_log_page.entries") for f in ("number", "presentation")}
    expected |= {f"call_log_page.entries.{f}" for f in ("id", "type", "started_ms", "sim_ref")}
    expected |= {f"contacts_page.contacts.{f}" for f in ("id", "display_name", "organization", "phones", "stable_id")}
    expected |= {f"contacts_page.contacts.phones.{f}" for f in ("number", "type", "label")}
    expected |= {f"{b}.operation_id" for b in ev.cat.OPERATION_BODIES}
    expected |= {f"{b}.correlation_id" for b in ev.cat.CORRELATED_BODIES}
    rejected = {s["expect"].get("field") for c in cases for s in c["steps"]} - {None, ""}
    uncovered = sorted(expected - rejected)
    if missing_bodies or uncovered:
        print(f"SELF-CHECK FAILED: bodies never accepted {sorted(missing_bodies)}; rule fields without a "
              f"rejecting vector {uncovered}", file=sys.stderr)
        return 1
    out = {
        "format": "simcompanion-envelope-vectors",
        "format_version": 2,
        "contract": "packages/protocol/MESSAGES.md (catalogue, protocol 1.1) on ENVELOPE.md (EV1 revision 2)",
        "generator": "packages/test-vectors/generator/gen_catalogue_vectors.py",
        "notes": ("Synthetic data only. Same case format as envelope-v1.json: each case runs its steps against one "
                  "fresh receiver; ACCEPT steps carry `decoded` in SF1 form (catalogue bodies: every field by "
                  "name, repeated as arrays, absent singular messages and optional scalars as null). Compare "
                  "parsed values; never re-serialize and compare bytes."),
        "cases": cases,
    }
    text = json.dumps(out, indent=1, ensure_ascii=False) + "\n"
    if "--check" in sys.argv:
        if not DEST.exists() or DEST.read_text() != text:
            print(f"STALE: {DEST} differs from generator output", file=sys.stderr)
            return 1
        print(f"OK: {DEST} is up to date ({len(cases)} cases)")
        return 0
    DEST.parent.mkdir(parents=True, exist_ok=True)
    DEST.write_text(text)
    print(f"wrote {DEST} ({len(cases)} cases)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
