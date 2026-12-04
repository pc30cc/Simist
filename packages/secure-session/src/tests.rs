//! Host tests of the spike: the published Noise vectors replayed through this wrapper, live
//! handshakes, and the negative cases ADR-0005 checklist item 7 lists (wrong PSK, wrong pinned
//! key, a bit flip at every offset, truncation, a replayed message 1, retry after an error,
//! an old key after unpairing). Kotlin/Swift bindings do not exist yet: replaying the vectors
//! through them is still open.

use super::*;
use serde_json::Value;

const VECTORS: &str = include_str!("../tests/vectors/cacophony-subset.json");

fn hexv(v: &Value, k: &str) -> Vec<u8> {
    hex::decode(v[k].as_str().unwrap_or_else(|| panic!("missing {k}"))).unwrap()
}

fn psk(v: &Value, k: &str) -> Option<[u8; KEY_LEN]> {
    let a = v.get(k)?.as_array()?;
    assert_eq!(a.len(), 1, "one PSK expected");
    Some(
        hex::decode(a[0].as_str().unwrap())
            .unwrap()
            .try_into()
            .unwrap(),
    )
}

/// Replays one vector through `Handshake` / `Session`, with the vector's fixed ephemeral keys.
fn replay(v: &Value) -> usize {
    let name = v["protocol_name"].as_str().unwrap();
    let pattern: &'static str = match name {
        PAIRING_PATTERN => PAIRING_PATTERN,
        RECONNECT_PATTERN => RECONNECT_PATTERN,
        other => panic!("unexpected vector {other}"),
    };
    let (is, ie, ip) = (
        hexv(v, "init_static"),
        hexv(v, "init_ephemeral"),
        hexv(v, "init_prologue"),
    );
    let (rs, re, rp) = (
        hexv(v, "resp_static"),
        hexv(v, "resp_ephemeral"),
        hexv(v, "resp_prologue"),
    );
    let irs = v
        .get("init_remote_static")
        .map(|_| hexv(v, "init_remote_static"));
    let rrs = v
        .get("resp_remote_static")
        .map(|_| hexv(v, "resp_remote_static"));
    let (ipsk, rpsk) = (psk(v, "init_psks"), psk(v, "resp_psks"));
    let side = |initiator: bool,
                local: &[u8],
                remote: Option<&Vec<u8>>,
                k: Option<&[u8; KEY_LEN]>,
                prologue: &[u8],
                eph: &[u8]| {
        let setup = Setup {
            pattern,
            initiator,
            local_private: local,
            remote_public: remote.map(|r| r.as_slice()),
            psk3: k,
            prologue,
        };
        let b = setup
            .builder()
            .unwrap()
            .fixed_ephemeral_key_for_testing_only(eph);
        Handshake::from_state(setup.build(b).unwrap())
    };
    let mut init = side(true, &is, irs.as_ref(), ipsk.as_ref(), &ip, &ie);
    let mut resp = side(false, &rs, rrs.as_ref(), rpsk.as_ref(), &rp, &re);

    let messages = v["messages"].as_array().unwrap();
    let mut i = 0;
    while !init.is_finished() {
        let (p, c) = (
            hexv(&messages[i], "payload"),
            hexv(&messages[i], "ciphertext"),
        );
        let (s, r) = if i % 2 == 0 {
            (&mut init, &mut resp)
        } else {
            (&mut resp, &mut init)
        };
        let wire = s.write_message(&p).unwrap();
        assert_eq!(
            hex::encode(&wire),
            hex::encode(&c),
            "{name} handshake message {i}"
        );
        assert_eq!(
            r.read_message(&wire).unwrap(),
            p,
            "{name} handshake payload {i}"
        );
        i += 1;
    }
    assert!(resp.is_finished());
    assert_eq!(
        hex::encode(init.handshake_hash().unwrap()),
        v["handshake_hash"].as_str().unwrap(),
        "{name} hash"
    );
    assert_eq!(init.handshake_hash(), resp.handshake_hash());
    // Both sides know the peer's static key at the end (KK: pinned; XKpsk3: learnt from message 3).
    assert!(init.peer_static().is_some() && resp.peer_static().is_some());
    if let Some(pinned) = &rrs {
        assert_eq!(resp.peer_static().unwrap().to_vec(), *pinned);
    }
    let (mut init, mut resp) = (init.into_session().unwrap(), resp.into_session().unwrap());
    for (j, m) in messages.iter().enumerate().skip(i) {
        let (p, c) = (hexv(m, "payload"), hexv(m, "ciphertext"));
        let (s, r) = if j % 2 == 0 {
            (&mut init, &mut resp)
        } else {
            (&mut resp, &mut init)
        };
        let wire = s.seal(&p).unwrap();
        assert_eq!(
            hex::encode(&wire),
            hex::encode(&c),
            "{name} transport message {j}"
        );
        assert_eq!(r.open(&wire).unwrap(), p, "{name} transport payload {j}");
    }
    messages.len()
}

#[test]
fn published_vectors_replay_through_the_wrapper() {
    let doc: Value = serde_json::from_str(VECTORS).unwrap();
    let vectors = doc["vectors"].as_array().unwrap();
    let mut names: Vec<&str> = vectors
        .iter()
        .map(|v| v["protocol_name"].as_str().unwrap())
        .collect();
    names.sort();
    assert_eq!(names, vec![RECONNECT_PATTERN, PAIRING_PATTERN]);
    let total: usize = vectors.iter().map(replay).sum();
    assert_eq!(total, 12, "6 messages per vector");
}

struct Keys {
    gateway: (Zeroizing<[u8; KEY_LEN]>, [u8; KEY_LEN]),
    companion: (Zeroizing<[u8; KEY_LEN]>, [u8; KEY_LEN]),
    psk: [u8; KEY_LEN],
}

fn keys() -> Keys {
    let mut psk = [0u8; KEY_LEN];
    for (i, b) in psk.iter_mut().enumerate() {
        *b = (i as u8).wrapping_mul(37).wrapping_add(11); // synthetic test PSK
    }
    Keys {
        gateway: generate_static_keypair().unwrap(),
        companion: generate_static_keypair().unwrap(),
        psk,
    }
}

const PROLOGUE: &[u8] = b"simcompanion test prologue v0";

/// Runs a pairing to the end, returning both sides; panics on any error.
fn pair(k: &Keys) -> (Handshake, Handshake, Vec<Vec<u8>>) {
    let mut c =
        Handshake::pairing_initiator(&k.companion.0[..], &k.gateway.1, &k.psk, PROLOGUE).unwrap();
    let mut g = Handshake::pairing_responder(&k.gateway.0[..], &k.psk, PROLOGUE).unwrap();
    let m1 = c.write_message(b"").unwrap();
    g.read_message(&m1).unwrap();
    let m2 = g.write_message(b"").unwrap();
    c.read_message(&m2).unwrap();
    let m3 = c.write_message(b"hello gateway").unwrap();
    assert_eq!(g.read_message(&m3).unwrap(), b"hello gateway");
    (c, g, vec![m1, m2, m3])
}

#[test]
fn pairing_then_reconnect_with_the_pinned_keys() {
    let k = keys();
    let (c, g, msgs) = pair(&k);
    assert_eq!(msgs.len(), 3);
    assert!(c.is_finished() && g.is_finished());
    assert_eq!(c.handshake_hash(), g.handshake_hash());
    assert_eq!(
        g.peer_static().unwrap(),
        k.companion.1,
        "the gateway learns the companion's key"
    );
    assert_eq!(c.peer_static().unwrap(), k.gateway.1);
    let (mut cs, mut gs) = (c.into_session().unwrap(), g.into_session().unwrap());
    for n in 0..50u32 {
        let rec = n.to_be_bytes().repeat(n as usize + 1);
        assert_eq!(gs.open(&cs.seal(&rec).unwrap()).unwrap(), rec);
        assert_eq!(cs.open(&gs.seal(&rec).unwrap()).unwrap(), rec);
    }

    // Reconnect: KK with the keys pinned during pairing.
    let mut c2 = Handshake::reconnect(true, &k.companion.0[..], &k.gateway.1, PROLOGUE).unwrap();
    let mut g2 = Handshake::reconnect(false, &k.gateway.0[..], &k.companion.1, PROLOGUE).unwrap();
    let m1 = c2.write_message(b"").unwrap();
    g2.read_message(&m1).unwrap();
    let m2 = g2.write_message(b"").unwrap();
    c2.read_message(&m2).unwrap();
    assert!(c2.is_finished() && g2.is_finished());
    let (mut cs, mut gs) = (c2.into_session().unwrap(), g2.into_session().unwrap());
    assert_eq!(
        gs.open(&cs.seal(b"after reconnect").unwrap()).unwrap(),
        b"after reconnect"
    );
}

#[test]
fn wrong_psk_is_rejected_at_message_3_and_poisons_the_gateway() {
    let k = keys();
    let mut other = k.psk;
    other[0] ^= 1;
    let mut c =
        Handshake::pairing_initiator(&k.companion.0[..], &k.gateway.1, &other, PROLOGUE).unwrap();
    let mut g = Handshake::pairing_responder(&k.gateway.0[..], &k.psk, PROLOGUE).unwrap();
    g.read_message(&c.write_message(b"").unwrap()).unwrap();
    c.read_message(&g.write_message(b"").unwrap()).unwrap();
    let m3 = c.write_message(b"").unwrap();
    assert_eq!(g.read_message(&m3), Err(SecureError::Rejected));
    assert!(g.is_poisoned());
    assert_eq!(
        g.read_message(&m3),
        Err(SecureError::Poisoned),
        "no retry with the same state"
    );
    assert_eq!(g.write_message(b""), Err(SecureError::Poisoned));
    assert!(g.into_session().is_err());
}

#[test]
fn secret_copies_are_exact_and_wiped_on_drop() {
    // ADR-0005 item 5: the wrapper's own copies of private keys and PSKs are `Zeroizing` (wiped when
    // dropped); the type annotations fail to compile if either becomes a plain array again.
    let (private, public): (Zeroizing<[u8; KEY_LEN]>, [u8; KEY_LEN]) =
        generate_static_keypair().unwrap();
    assert_ne!(*private, [0u8; KEY_LEN]);
    assert_ne!(public, [0u8; KEY_LEN]);
    let copy: Zeroizing<[u8; KEY_LEN]> = crate::secret_key(&[7u8; KEY_LEN]).unwrap();
    assert_eq!(*copy, [7u8; KEY_LEN]);
    for len in [0, KEY_LEN - 1, KEY_LEN + 1] {
        assert_eq!(
            crate::secret_key(&vec![7u8; len]).err(),
            Some(SecureError::InvalidKey)
        );
    }
}

#[test]
fn wrong_gateway_key_from_the_qr_is_rejected() {
    let k = keys();
    let impostor = generate_static_keypair().unwrap();
    // The companion expects the gateway key from the QR code; an impostor answers.
    let mut c =
        Handshake::pairing_initiator(&k.companion.0[..], &k.gateway.1, &k.psk, PROLOGUE).unwrap();
    let mut g = Handshake::pairing_responder(&impostor.0[..], &k.psk, PROLOGUE).unwrap();
    // Message 1 is encrypted to the expected gateway key (es), so the impostor cannot read it.
    assert_eq!(
        g.read_message(&c.write_message(b"").unwrap()),
        Err(SecureError::Rejected)
    );
}

#[test]
fn old_pinned_key_after_unpair_is_rejected_on_reconnect() {
    let k = keys();
    let rotated = generate_static_keypair().unwrap(); // the companion re-keyed after unpair
    let mut c = Handshake::reconnect(true, &rotated.0[..], &k.gateway.1, PROLOGUE).unwrap();
    let mut g = Handshake::reconnect(false, &k.gateway.0[..], &k.companion.1, PROLOGUE).unwrap();
    assert_eq!(
        g.read_message(&c.write_message(b"").unwrap()),
        Err(SecureError::Rejected)
    );
    // And the other way: the gateway still pins a key the companion no longer has.
    let mut c = Handshake::reconnect(true, &k.companion.0[..], &k.gateway.1, PROLOGUE).unwrap();
    let mut g = Handshake::reconnect(false, &rotated.0[..], &k.companion.1, PROLOGUE).unwrap();
    assert_eq!(
        g.read_message(&c.write_message(b"").unwrap()),
        Err(SecureError::Rejected)
    );
}

#[test]
fn prologue_mismatch_is_rejected() {
    let k = keys();
    let mut c =
        Handshake::pairing_initiator(&k.companion.0[..], &k.gateway.1, &k.psk, b"v0").unwrap();
    let mut g = Handshake::pairing_responder(&k.gateway.0[..], &k.psk, b"v1").unwrap();
    assert_eq!(
        g.read_message(&c.write_message(b"").unwrap()),
        Err(SecureError::Rejected)
    );
}

/// Flips every bit of every byte of each handshake message, one at a time, into a fresh pair of
/// handshakes advanced to that message: every flip must be rejected by the receiver.
#[test]
fn every_bit_flip_in_every_handshake_message_is_rejected() {
    let k = keys();
    let mut checked = 0;
    for target in 0..3 {
        // Fixed ephemerals so that each fresh run produces the same messages.
        let (ce, ge) = ([7u8; KEY_LEN], [9u8; KEY_LEN]);
        let fresh = || {
            let cs = Setup {
                pattern: PAIRING_PATTERN,
                initiator: true,
                local_private: &k.companion.0[..],
                remote_public: Some(&k.gateway.1),
                psk3: Some(&k.psk),
                prologue: PROLOGUE,
            };
            let gs = Setup {
                pattern: PAIRING_PATTERN,
                initiator: false,
                local_private: &k.gateway.0[..],
                remote_public: None,
                psk3: Some(&k.psk),
                prologue: PROLOGUE,
            };
            let c = Handshake::from_state(
                cs.build(
                    cs.builder()
                        .unwrap()
                        .fixed_ephemeral_key_for_testing_only(&ce),
                )
                .unwrap(),
            );
            let g = Handshake::from_state(
                gs.build(
                    gs.builder()
                        .unwrap()
                        .fixed_ephemeral_key_for_testing_only(&ge),
                )
                .unwrap(),
            );
            (c, g)
        };
        let (_, _, msgs) = {
            let (mut c, mut g) = fresh();
            let m1 = c.write_message(b"").unwrap();
            g.read_message(&m1).unwrap();
            let m2 = g.write_message(b"").unwrap();
            c.read_message(&m2).unwrap();
            let m3 = c.write_message(b"payload in message 3").unwrap();
            g.read_message(&m3).unwrap();
            (c, g, vec![m1, m2, m3])
        };
        let len = msgs[target].len();
        for byte in 0..len {
            for bit in 0..8 {
                let (mut c, mut g) = fresh();
                // Advance to the target message.
                for m in 0..target {
                    let (s, r) = if m % 2 == 0 {
                        (&mut c, &mut g)
                    } else {
                        (&mut g, &mut c)
                    };
                    let w = s
                        .write_message(if m == 2 { b"payload in message 3" } else { b"" })
                        .unwrap();
                    assert_eq!(w, msgs[m]);
                    r.read_message(&w).unwrap();
                }
                let (s, r) = if target % 2 == 0 {
                    (&mut c, &mut g)
                } else {
                    (&mut g, &mut c)
                };
                let mut w = s
                    .write_message(if target == 2 {
                        b"payload in message 3"
                    } else {
                        b""
                    })
                    .unwrap();
                assert_eq!(w, msgs[target]);
                w[byte] ^= 1 << bit;
                assert!(
                    r.read_message(&w).is_err(),
                    "message {} byte {byte} bit {bit} accepted",
                    target + 1
                );
                assert!(r.is_poisoned());
                checked += 1;
            }
        }
    }
    // XKpsk3 sizes: 48 (e, es + tag), 48 (e, ee + tag), 64 + payload (s, se, psk + tags).
    assert_eq!(checked, (48 + 48 + 64 + 20) * 8);
}

#[test]
fn truncated_handshake_messages_are_rejected() {
    let k = keys();
    let (_, _, msgs) = pair(&k);
    for cut in 0..msgs[0].len() {
        let mut g = Handshake::pairing_responder(&k.gateway.0[..], &k.psk, PROLOGUE).unwrap();
        assert!(
            g.read_message(&msgs[0][..cut]).is_err(),
            "message 1 cut at {cut} accepted"
        );
    }
}

#[test]
fn replayed_message_1_cannot_finish_a_handshake() {
    let k = keys();
    let (_, _, msgs) = pair(&k);
    // An observer replays the first message to the gateway. The gateway answers, but only the
    // original companion (who holds that ephemeral key) could read the answer and finish; the
    // replayed run cannot be completed with the recorded message 3, because message 2 differs.
    let mut g = Handshake::pairing_responder(&k.gateway.0[..], &k.psk, PROLOGUE).unwrap();
    g.read_message(&msgs[0]).unwrap();
    let m2 = g.write_message(b"").unwrap();
    assert_ne!(m2, msgs[1], "a fresh gateway ephemeral key");
    assert_eq!(g.read_message(&msgs[2]), Err(SecureError::Rejected));
}

#[test]
fn transport_records_are_fail_closed() {
    let k = keys();
    let (c, g, _) = pair(&k);
    let (mut cs, mut gs) = (c.into_session().unwrap(), g.into_session().unwrap());
    let r1 = cs.seal(b"record 1").unwrap();
    let r2 = cs.seal(b"record 2").unwrap();
    // Out of order: record 2 first fails and ends the session (LF1 is ordered, ADR-0004).
    assert_eq!(gs.open(&r2), Err(SecureError::Rejected));
    assert!(gs.is_poisoned());
    assert_eq!(gs.open(&r1), Err(SecureError::Poisoned));

    // A replayed record fails too.
    let (c, g, _) = pair(&k);
    let (mut cs, mut gs) = (c.into_session().unwrap(), g.into_session().unwrap());
    let r1 = cs.seal(b"record 1").unwrap();
    gs.open(&r1).unwrap();
    assert_eq!(gs.open(&r1), Err(SecureError::Rejected));

    // Short input, and a flipped bit in the tag.
    let (_, g, _) = pair(&k);
    let mut gs = g.into_session().unwrap();
    assert_eq!(gs.open(&[0u8; TAG_LEN - 1]), Err(SecureError::Rejected));
    assert!(gs.is_poisoned(), "a short record also ends the session");
    let (c, g, _) = pair(&k);
    let (mut cs, mut gs) = (c.into_session().unwrap(), g.into_session().unwrap());
    let mut r = cs.seal(b"x").unwrap();
    let last = r.len() - 1;
    r[last] ^= 0x80;
    assert_eq!(gs.open(&r), Err(SecureError::Rejected));
}

#[test]
fn limits_and_misuse_are_errors_not_panics() {
    let k = keys();
    assert_eq!(
        Handshake::pairing_initiator(&k.companion.0[..31], &k.gateway.1, &k.psk, PROLOGUE).err(),
        Some(SecureError::InvalidKey)
    );
    assert_eq!(
        Handshake::reconnect(true, &k.companion.0[..], &k.gateway.1[..5], PROLOGUE).err(),
        Some(SecureError::InvalidKey)
    );
    // The responder writing first is out of turn, and poisons it.
    let mut g = Handshake::pairing_responder(&k.gateway.0[..], &k.psk, PROLOGUE).unwrap();
    assert_eq!(g.write_message(b""), Err(SecureError::OutOfTurn));
    assert!(g.is_poisoned());
    // A session before the end of the handshake.
    let c =
        Handshake::pairing_initiator(&k.companion.0[..], &k.gateway.1, &k.psk, PROLOGUE).unwrap();
    assert_eq!(c.into_session().err(), Some(SecureError::NotFinished));
    // Oversized records: refused without consuming a nonce.
    let (c, g, _) = pair(&k);
    let (mut cs, mut gs) = (c.into_session().unwrap(), g.into_session().unwrap());
    assert_eq!(
        cs.seal(&vec![0u8; MAX_PAYLOAD_LEN + 1]),
        Err(SecureError::TooLarge)
    );
    assert!(!cs.is_poisoned());
    let big = vec![0x5Au8; MAX_PAYLOAD_LEN];
    assert_eq!(gs.open(&cs.seal(&big).unwrap()).unwrap(), big);
}
