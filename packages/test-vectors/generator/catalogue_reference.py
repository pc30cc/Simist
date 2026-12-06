#!/usr/bin/env python3
"""Independent reference of the application message catalogue rules (packages/protocol/MESSAGES.md).

Works on SF1 semantic values (dicts, see packages/test-vectors/differential/README.md), so it can
be fed by the hand-written codec (gen_envelope_vectors.py) or by the official runtime
(differential.py). Rules are written from MESSAGES.md, not from the Kotlin or Swift code.
`violation(name, fields, envelope)` returns the first violated rule's `field`, or None.
Synthetic data only.
"""
from __future__ import annotations

import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CONSTANTS = json.loads((ROOT / "packages/protocol/constants.json").read_text())
CAT = CONSTANTS["catalogue"]
LIM = CONSTANTS["limits"]

BODIES = CAT["bodies"]                      # name -> {"direction", "channels"}
CHANNELS = {"control": 1, "bulk": 2, "media": 3}
DIRECTIONS = {"GATEWAY_TO_COMPANION": {1}, "COMPANION_TO_GATEWAY": {2}, "BOTH": {1, 2}}

# Bodies whose envelope must carry an operation_id (sensitive commands, ENVELOPE.md §9).
OPERATION_BODIES = {"sms_send", "sms_modify", "call_command", "call_dial", "ussd_request"}
# Bodies that answer a request and must carry the envelope correlation_id.
CORRELATED_BODIES = {"sms_page", "contacts_page", "call_log_page", "reconcile_result"}

# Binding enums: value must be one of these (0 and unknown reject the message).
KNOWN_DATASET = {1, 2, 3}
KNOWN_SMS_EVENT_KIND = {1, 2, 3}
KNOWN_MODIFY_ACTION = {1, 2}
KNOWN_CALL_ACTION = {1, 2, 3, 4, 5, 6}
KNOWN_L2CAP_PURPOSE = {1, 2}

STATE_ERROR_REQUIRED = {6, 8}               # FAILED, REFUSED
STATE_ERROR_FORBIDDEN = {1, 2, 3, 4, 5}     # ACCEPTED .. DELIVERY_REPORTED
CALL_STATUS_ENDED = 8
CALL_STATUS_KNOWN = set(range(1, 10))
CALL_ACTION_DTMF = 6
PRESENTATION_ALLOWED = 1
PHONE_TYPE_CUSTOM = 6
EVENT_RECEIVED, EVENT_CHANGED, EVENT_REMOVED = 1, 2, 3

DESTINATION_RE = re.compile(r"\+?[0-9]{1,%d}" % CAT["max_destination_digits"])
OBSERVED_NUMBER_RE = re.compile(r"[0-9+*#]*")
STORED_NUMBER_RE = re.compile(r"[0-9+*#,;() ./\-]+")
DTMF_RE = re.compile(r"[0-9*#A-D]+")
USSD_RE = re.compile(r"[*#][0-9*#]+#")


def nbytes(h: str) -> int:
    return len(h) // 2


def control(c: str) -> bool:
    o = ord(c)
    return o < 0x20 or 0x7F <= o <= 0x9F


def plain_text(s: str, lo: int, hi: int) -> bool:
    """lo..hi code points, no C0/C1 control characters."""
    return lo <= len(s) <= hi and not any(control(c) for c in s)


def body_text(s: str, lo: int, hi: int) -> bool:
    """lo..hi code points; control characters other than TAB, LF, CR are not allowed."""
    return lo <= len(s) <= hi and not any(control(c) and c not in "\t\n\r" for c in s)


def ref_ok(h: str, optional: bool) -> bool:
    n = nbytes(h)
    return (optional and n == 0) or CAT["min_ref_bytes"] <= n <= CAT["max_ref_bytes"]


def op_ok(h: str) -> bool:
    return nbytes(h) == LIM["operation_id_bytes"]


def u64(v) -> int:
    return int(v)


def ranges_ok(ranges: list, window: dict | None = None) -> bool:
    if len(ranges) > CAT["max_id_ranges"]:
        return False
    prev = None
    for r in ranges:
        a, b = u64(r["first"]), u64(r["last"])
        if not 1 <= a <= b:
            return False
        if prev is not None and a <= prev:
            return False
        if window is not None and not (u64(window["first"]) <= a and b <= u64(window["last"])):
            return False
        prev = b
    return True


def window_ok(w) -> bool:
    return w is not None and 1 <= u64(w["first"]) <= u64(w["last"])


def unique_nonzero(values: list) -> bool:
    return all(v != 0 for v in values) and len(set(values)) == len(values)


def number_charset_ok(s: str) -> bool:
    return len(s) <= CAT["max_number_chars"] and OBSERVED_NUMBER_RE.fullmatch(s) is not None


# ------------------------------------------------------------------ admission (MESSAGES.md §2)

def admitted(name: str, direction: int, channel: int, minor: int) -> bool:
    spec = BODIES[name]
    return (channel in {CHANNELS[c] for c in spec["channels"]}
            and direction in DIRECTIONS[spec["direction"]]
            and minor >= CAT["protocol_minor"])


# ------------------------------------------------------------------ element rules

def sms_message(p: str, m: dict, seen: set | None) -> str | None:
    i = u64(m["id"])
    if i == 0 or (seen is not None and i in seen):
        return f"{p}.id"
    if seen is not None:
        seen.add(i)
    if not plain_text(m["address"], 0, CAT["max_address_chars"]):
        return f"{p}.address"
    if m["box"] == 0:
        return f"{p}.box"
    if not body_text(m["body"], 0, CAT["max_sms_body_chars"]):
        return f"{p}.body"
    if u64(m["timestamp_ms"]) == 0:
        return f"{p}.timestamp_ms"
    if not ref_ok(m["sim_ref"], optional=True):
        return f"{p}.sim_ref"
    if nbytes(m["operation_id"]) not in (0, LIM["operation_id_bytes"]):
        return f"{p}.operation_id"
    if m["segment_count"] > CAT["max_sms_segments"]:
        return f"{p}.segment_count"
    return None


def call_state(p: str, c: dict, seen: set | None) -> str | None:
    if not ref_ok(c["call_ref"], optional=False) or (seen is not None and c["call_ref"] in seen):
        return f"{p}.call_ref"
    if seen is not None:
        seen.add(c["call_ref"])
    if u64(c["revision"]) == 0:
        return f"{p}.revision"
    if c["direction"] == 0:
        return f"{p}.direction"
    if c["status"] == 0:
        return f"{p}.status"
    if not ref_ok(c["sim_ref"], optional=True):
        return f"{p}.sim_ref"
    if not number_charset_ok(c["number"]):
        return f"{p}.number"
    if c["presentation"] == 0:
        return f"{p}.presentation"
    if c["number"] and c["presentation"] != PRESENTATION_ALLOWED:
        return f"{p}.number"
    acts = c["supported_actions"]
    if len(acts) > CAT["max_call_actions"] or not unique_nonzero(acts):
        return f"{p}.supported_actions"
    if c["status"] == CALL_STATUS_ENDED and c["end_cause"] == 0:
        return f"{p}.end_cause"
    if c["status"] in CALL_STATUS_KNOWN and c["status"] != CALL_STATUS_ENDED and c["end_cause"] != 0:
        return f"{p}.end_cause"
    if nbytes(c["operation_id"]) not in (0, LIM["operation_id_bytes"]):
        return f"{p}.operation_id"
    if c["emergency"] and acts:
        return f"{p}.emergency"
    return None


def presented_number(p: str, number: str, presentation: int) -> str | None:
    if not number_charset_ok(number):
        return f"{p}.number"
    if presentation == 0:
        return f"{p}.presentation"
    if number and presentation != PRESENTATION_ALLOWED:
        return f"{p}.number"
    return None


def cursor_ok(h: str, required: bool) -> bool:
    return (0 if not required else 1) <= nbytes(h) <= CAT["max_cursor_bytes"]


# ------------------------------------------------------------------ body rules (MESSAGES.md §4)

def violation(name: str, b: dict, e: dict) -> str | None:  # noqa: C901 (one table, in spec order)
    if name in OPERATION_BODIES and not op_ok(e["operation_id"]):
        return f"{name}.operation_id"
    if name in CORRELATED_BODIES and not e["correlation_id"]:
        return f"{name}.correlation_id"

    if name == "l2cap_offer":
        if nbytes(b["offer_id"]) != 16:
            return "l2cap_offer.offer_id"
        if not CAT["l2cap_min_psm"] <= b["psm"] <= CAT["l2cap_max_psm"]:
            return "l2cap_offer.psm"
        if b["purpose"] not in KNOWN_L2CAP_PURPOSE:
            return "l2cap_offer.purpose"
        if not 1 <= b["valid_for_ms"] <= CAT["max_l2cap_offer_valid_ms"]:
            return "l2cap_offer.valid_for_ms"
    elif name == "l2cap_bind":
        if nbytes(b["offer_id"]) != 16:
            return "l2cap_bind.offer_id"
        if b["purpose"] not in KNOWN_L2CAP_PURPOSE:
            return "l2cap_bind.purpose"
    elif name == "l2cap_release":
        if nbytes(b["offer_id"]) != 16:
            return "l2cap_release.offer_id"
        if b["reason"] == 0:
            return "l2cap_release.reason"
    elif name == "synthetic_event":
        if b["seq"] == 0:
            return "synthetic_event.seq"
    elif name == "operation_update":
        if not op_ok(b["operation_id"]) or (e["operation_id"] and e["operation_id"] != b["operation_id"]):
            return "operation_update.operation_id"
        if b["kind"] == 0:
            return "operation_update.kind"
        if b["state"] == 0:
            return "operation_update.state"
        if b["revision"] == 0:
            return "operation_update.revision"
        if (b["state"] in STATE_ERROR_REQUIRED and b["error_code"] == 0) or (
                b["state"] in STATE_ERROR_FORBIDDEN and b["error_code"] != 0):
            return "operation_update.error_code"
        if not ref_ok(b["call_ref"], optional=True):
            return "operation_update.call_ref"
        n = b["segment_count"]
        if n > CAT["max_sms_segments"]:
            return "operation_update.segment_count"
        if (b["segments_sent"] > n or b["segments_delivered"] > n or b["segments_failed"] > n
                or b["segments_sent"] + b["segments_failed"] > n):
            return "operation_update.segments"
    elif name == "status_request":
        pass
    elif name == "sms_page":
        msgs = b["messages"]
        if len(msgs) > CAT["max_page_items"]:
            return "sms_page.messages"
        seen: set = set()
        for m in msgs:
            f = sms_message("sms_page.messages", m, seen)
            if f:
                return f
        if not cursor_ok(b["next_cursor"], required=True):
            return "sms_page.next_cursor"
    elif name == "sms_event":
        k = b["kind"]
        if k not in KNOWN_SMS_EVENT_KIND:
            return "sms_event.kind"
        if k in (EVENT_RECEIVED, EVENT_CHANGED):
            if b["message"] is None:
                return "sms_event.message"
            f = sms_message("sms_event.message", b["message"], None)
            if f:
                return f
            if u64(b["removed_id"]) != 0:
                return "sms_event.removed_id"
        else:
            if b["message"] is not None:
                return "sms_event.message"
            if u64(b["removed_id"]) == 0:
                return "sms_event.removed_id"
        if u64(b["event_seq"]) == 0:
            return "sms_event.event_seq"
    elif name == "sms_send":
        if not ref_ok(b["sim_ref"], optional=False):
            return "sms_send.sim_ref"
        if not DESTINATION_RE.fullmatch(b["destination"]):
            return "sms_send.destination"
        if not body_text(b["body"], 1, CAT["max_sms_body_chars"]):
            return "sms_send.body"
    elif name == "sms_modify":
        if b["action"] not in KNOWN_MODIFY_ACTION:
            return "sms_modify.action"
        ids = [u64(i) for i in b["ids"]]
        if not 1 <= len(ids) <= CAT["max_modify_ids"] or not unique_nonzero(ids):
            return "sms_modify.ids"
    elif name == "call_state":
        return call_state("call_state", b, None)
    elif name == "call_snapshot":
        calls = b["calls"]
        if len(calls) > CAT["max_calls"]:
            return "call_snapshot.calls"
        seen = set()
        for c in calls:
            f = call_state("call_snapshot.calls", c, seen)
            if f:
                return f
    elif name == "call_command":
        if not ref_ok(b["call_ref"], optional=False):
            return "call_command.call_ref"
        if b["action"] not in KNOWN_CALL_ACTION:
            return "call_command.action"
        d = b["dtmf_digits"]
        if b["action"] == CALL_ACTION_DTMF:
            if not (len(d) <= CAT["max_dtmf_digits"] and DTMF_RE.fullmatch(d)):
                return "call_command.dtmf_digits"
        elif d:
            return "call_command.dtmf_digits"
    elif name == "call_dial":
        if not ref_ok(b["sim_ref"], optional=False):
            return "call_dial.sim_ref"
        if not DESTINATION_RE.fullmatch(b["number"]):
            return "call_dial.number"
    elif name == "missed_call":
        if not ref_ok(b["call_ref"], optional=False):
            return "missed_call.call_ref"
        f = presented_number("missed_call", b["number"], b["presentation"])
        if f:
            return f
        if not ref_ok(b["sim_ref"], optional=True):
            return "missed_call.sim_ref"
        if u64(b["started_ms"]) == 0:
            return "missed_call.started_ms"
    elif name == "sync_request":
        if b["dataset"] not in KNOWN_DATASET:
            return "sync_request.dataset"
        if not cursor_ok(b["cursor"], required=False):
            return "sync_request.cursor"
        if not 1 <= b["page_size"] <= CAT["max_page_items"]:
            return "sync_request.page_size"
        if not ranges_ok(b["fetch_ids"]) or (b["fetch_ids"] and b["cursor"]):
            return "sync_request.fetch_ids"
    elif name == "reconcile_request":
        if b["dataset"] not in KNOWN_DATASET:
            return "reconcile_request.dataset"
        if not window_ok(b["window"]):
            return "reconcile_request.window"
        if not ranges_ok(b["held"], b["window"]):
            return "reconcile_request.held"
    elif name == "reconcile_result":
        if b["dataset"] not in KNOWN_DATASET:
            return "reconcile_result.dataset"
        if not window_ok(b["window"]):
            return "reconcile_result.window"
        if not ranges_ok(b["removed"], b["window"]):
            return "reconcile_result.removed"
        if not ranges_ok(b["missing"], b["window"]):
            return "reconcile_result.missing"
    elif name == "dataset_changed":
        if b["dataset"] == 0:
            return "dataset_changed.dataset"
        if u64(b["event_seq"]) == 0:
            return "dataset_changed.event_seq"
    elif name == "contacts_page":
        cs = b["contacts"]
        if len(cs) > CAT["max_page_items"]:
            return "contacts_page.contacts"
        seen = set()
        seen_stable = set()
        for c in cs:
            p = "contacts_page.contacts"
            i = u64(c["id"])
            if i == 0 or i in seen:
                return f"{p}.id"
            seen.add(i)
            if not plain_text(c["display_name"], 0, CAT["max_name_chars"]):
                return f"{p}.display_name"
            if not plain_text(c["organization"], 0, CAT["max_name_chars"]):
                return f"{p}.organization"
            if len(c["phones"]) > CAT["max_contact_phones"]:
                return f"{p}.phones"
            for ph in c["phones"]:
                q = f"{p}.phones"
                if not (len(ph["number"]) <= CAT["max_number_chars"] and STORED_NUMBER_RE.fullmatch(ph["number"])):
                    return f"{q}.number"
                if ph["type"] == 0:
                    return f"{q}.type"
                if not plain_text(ph["label"], 0, CAT["max_label_chars"]) or (
                        ph["label"] and ph["type"] != PHONE_TYPE_CUSTOM):
                    return f"{q}.label"
            # Empty (a gateway built before the field) or exactly contact_stable_id_bytes; unique when set.
            sid = c["stable_id"].lower()
            if nbytes(sid) not in (0, CAT["contact_stable_id_bytes"]) or (sid and sid in seen_stable):
                return f"{p}.stable_id"
            if sid:
                seen_stable.add(sid)
        if not cursor_ok(b["next_cursor"], required=True):
            return "contacts_page.next_cursor"
    elif name == "call_log_page":
        es = b["entries"]
        if len(es) > CAT["max_page_items"]:
            return "call_log_page.entries"
        seen = set()
        for c in es:
            p = "call_log_page.entries"
            i = u64(c["id"])
            if i == 0 or i in seen:
                return f"{p}.id"
            seen.add(i)
            f = presented_number(p, c["number"], c["presentation"])
            if f:
                return f
            if c["type"] == 0:
                return f"{p}.type"
            if u64(c["started_ms"]) == 0:
                return f"{p}.started_ms"
            if not ref_ok(c["sim_ref"], optional=True):
                return f"{p}.sim_ref"
        if not cursor_ok(b["next_cursor"], required=True):
            return "call_log_page.next_cursor"
    elif name == "ussd_request":
        if not ref_ok(b["sim_ref"], optional=False):
            return "ussd_request.sim_ref"
        c = b["code"]
        if not (len(c) <= CAT["max_ussd_code_chars"] and USSD_RE.fullmatch(c)):
            return "ussd_request.code"
    elif name == "ussd_response":
        if not op_ok(b["operation_id"]):
            return "ussd_response.operation_id"
        if not body_text(b["text"], 0, CAT["max_ussd_text_chars"]):
            return "ussd_response.text"
    elif name == "ussd_session_ended":
        if not op_ok(b["operation_id"]):
            return "ussd_session_ended.operation_id"
        if b["reason"] == 0:
            return "ussd_session_ended.reason"
    else:
        raise AssertionError(f"not a catalogue body: {name}")
    return None


def device_status_extension(b: dict) -> str | None:
    """Minor-1 rules of device_status, run after the 1.0 rules (per SIM, then the lists)."""
    for s in b["sims"]:
        if s["slot_index"] is not None and s["slot_index"] > CAT["max_slot_index"]:
            return "device_status.sims.slot_index"
        if not plain_text(s["carrier_name"], 0, CAT["max_carrier_name_chars"]):
            return "device_status.sims.carrier_name"
        if s["signal_level"] is not None and s["signal_level"] > CAT["max_signal_level"]:
            return "device_status.sims.signal_level"
    if len(b["roles_held"]) > CAT["max_roles"] or not unique_nonzero(b["roles_held"]):
        return "device_status.roles_held"
    if len(b["features"]) > CAT["max_features"] or not unique_nonzero(b["features"]):
        return "device_status.features"
    return None
