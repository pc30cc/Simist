//! SIM Companion secure-session core (ADR-0005 candidate A: `snow`). **Spike, PROPOSED.**
//!
//! A thin, fail-closed wrapper over `snow` for the two standard Noise patterns ADR-0005 rev 3
//! names: `XKpsk3` for the first pairing (the companion knows the gateway's static key and a
//! one-time PSK from the QR code) and `KK` for reconnects (both sides know each other's static
//! key). There is no custom cryptography here: every primitive, the handshake and the record
//! protection are `snow`'s. This file only fixes the parameters, maps errors without panicking and
//! enforces "no retry with the same state": after any error a [`Handshake`] or a [`Session`] is
//! poisoned and refuses every later call, so the caller must discard it and start a new one.
//!
//! Not decided here (ADR-0005 checklist item 3, open): which side displays the QR code, the PSK's
//! single use and expiry, the prologue's contents, pinned-key storage (item 6), and the FFI
//! surface for Kotlin and Swift (items 4 and 5).

use snow::{params::NoiseParams, Builder, HandshakeState, TransportState};
use zeroize::{Zeroize, Zeroizing};

pub mod ffi;

uniffi::setup_scaffolding!();

/// First pairing: the initiator (companion) knows the responder's (gateway's) static public key
/// and both know the one-time PSK, mixed in after the last handshake message (psk3).
pub const PAIRING_PATTERN: &str = "Noise_XKpsk3_25519_ChaChaPoly_SHA256";
/// Reconnect after pairing: both sides know each other's static public key.
pub const RECONNECT_PATTERN: &str = "Noise_KK_25519_ChaChaPoly_SHA256";

/// X25519 key length, also the PSK length.
pub const KEY_LEN: usize = 32;
/// ChaChaPoly tag length added to every protected payload.
pub const TAG_LEN: usize = 16;
/// The Noise maximum message length (65 535 bytes), for handshake and transport messages alike.
pub const MAX_MESSAGE_LEN: usize = 65_535;
/// The largest payload one transport message can carry.
pub const MAX_PAYLOAD_LEN: usize = MAX_MESSAGE_LEN - TAG_LEN;

/// Every failure, without detail that could help an attacker; no panic crosses this API.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Error)]
pub enum SecureError {
    /// A key or PSK has the wrong length or is not usable.
    InvalidKey,
    /// The peer's message failed authentication or decoding (wrong key, wrong PSK, tampering).
    Rejected,
    /// write was called when a read was due, or the other way round.
    OutOfTurn,
    /// The payload or message exceeds the Noise limit.
    TooLarge,
    /// The handshake has not finished, so there is no session yet.
    NotFinished,
    /// An earlier error ended this object: discard it and start again with fresh state.
    Poisoned,
    /// The random source or another internal step failed.
    Internal,
}

impl std::fmt::Display for SecureError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        std::fmt::Debug::fmt(self, f)
    }
}

impl std::error::Error for SecureError {}

impl From<snow::Error> for SecureError {
    fn from(e: snow::Error) -> Self {
        match e {
            snow::Error::Decrypt | snow::Error::Dh => SecureError::Rejected,
            snow::Error::Input => SecureError::TooLarge,
            snow::Error::State(_) => SecureError::OutOfTurn,
            snow::Error::Prereq(_) => SecureError::InvalidKey,
            snow::Error::Rng => SecureError::Internal,
            _ => SecureError::Internal,
        }
    }
}

/// A new static X25519 key pair `(private, public)`. The private half belongs in platform key
/// storage (Android Keystore-protected storage, iOS Keychain; checklist item 6, open).
/// The private half is wiped when the returned value is dropped, and snow's copy before this returns.
pub fn generate_static_keypair() -> Result<(Zeroizing<[u8; KEY_LEN]>, [u8; KEY_LEN]), SecureError> {
    let mut kp = Builder::new(params(PAIRING_PATTERN)?).generate_keypair()?;
    let private = secret_key(&kp.private);
    kp.private.zeroize();
    Ok((private?, key(&kp.public)?))
}

/// A copy of a private key or PSK that is wiped when dropped. Copied in place, so no unwiped
/// temporary holds the bytes.
pub(crate) fn secret_key(bytes: &[u8]) -> Result<Zeroizing<[u8; KEY_LEN]>, SecureError> {
    if bytes.len() != KEY_LEN {
        return Err(SecureError::InvalidKey);
    }
    let mut out = Zeroizing::new([0u8; KEY_LEN]);
    out.copy_from_slice(bytes);
    Ok(out)
}

/// Errors while reading what the peer sent: anything but a state error means the input was bad.
fn incoming(e: SecureError) -> SecureError {
    match e {
        SecureError::TooLarge | SecureError::InvalidKey => SecureError::Rejected,
        other => other,
    }
}

fn params(pattern: &str) -> Result<NoiseParams, SecureError> {
    pattern.parse().map_err(|_| SecureError::Internal)
}

fn key(bytes: &[u8]) -> Result<[u8; KEY_LEN], SecureError> {
    bytes.try_into().map_err(|_| SecureError::InvalidKey)
}

/// The settings of one handshake, kept so that tests can rebuild it with a fixed ephemeral key.
#[derive(Clone)]
pub(crate) struct Setup<'a> {
    pub(crate) pattern: &'static str,
    pub(crate) initiator: bool,
    pub(crate) local_private: &'a [u8],
    pub(crate) remote_public: Option<&'a [u8]>,
    pub(crate) psk3: Option<&'a [u8; KEY_LEN]>,
    pub(crate) prologue: &'a [u8],
}

impl<'a> Setup<'a> {
    pub(crate) fn builder(&self) -> Result<Builder<'a>, SecureError> {
        if self.local_private.len() != KEY_LEN
            || self.remote_public.is_some_and(|k| k.len() != KEY_LEN)
        {
            return Err(SecureError::InvalidKey);
        }
        let mut b = Builder::new(params(self.pattern)?)
            .local_private_key(self.local_private)?
            .prologue(self.prologue)?;
        if let Some(k) = self.remote_public {
            b = b.remote_public_key(k)?;
        }
        if let Some(psk) = self.psk3 {
            b = b.psk(3, psk)?;
        }
        Ok(b)
    }

    pub(crate) fn build(&self, b: Builder<'_>) -> Result<HandshakeState, SecureError> {
        Ok(if self.initiator {
            b.build_initiator()?
        } else {
            b.build_responder()?
        })
    }
}

/// One handshake in progress. Messages alternate, initiator first. Any error poisons it.
pub struct Handshake {
    state: Option<HandshakeState>,
}

impl Handshake {
    fn new(setup: Setup<'_>) -> Result<Self, SecureError> {
        let state = setup.build(setup.builder()?)?;
        Ok(Self { state: Some(state) })
    }

    #[cfg(any(test, feature = "vector-testing"))]
    pub(crate) fn from_state(state: HandshakeState) -> Self {
        Self { state: Some(state) }
    }

    /// Companion side of the first pairing: `gateway_public` and `psk` come from the QR code.
    pub fn pairing_initiator(
        local_private: &[u8],
        gateway_public: &[u8],
        psk: &[u8; KEY_LEN],
        prologue: &[u8],
    ) -> Result<Self, SecureError> {
        Self::new(Setup {
            pattern: PAIRING_PATTERN,
            initiator: true,
            local_private,
            remote_public: Some(gateway_public),
            psk3: Some(psk),
            prologue,
        })
    }

    /// Gateway side of the first pairing: it learns the companion's static key from message 3.
    pub fn pairing_responder(
        local_private: &[u8],
        psk: &[u8; KEY_LEN],
        prologue: &[u8],
    ) -> Result<Self, SecureError> {
        Self::new(Setup {
            pattern: PAIRING_PATTERN,
            initiator: false,
            local_private,
            remote_public: None,
            psk3: Some(psk),
            prologue,
        })
    }

    /// Either side of a reconnect, with the peer's pinned static key.
    pub fn reconnect(
        initiator: bool,
        local_private: &[u8],
        peer_public: &[u8],
        prologue: &[u8],
    ) -> Result<Self, SecureError> {
        Self::new(Setup {
            pattern: RECONNECT_PATTERN,
            initiator,
            local_private,
            remote_public: Some(peer_public),
            psk3: None,
            prologue,
        })
    }

    fn with_state<T>(
        &mut self,
        f: impl FnOnce(&mut HandshakeState) -> Result<T, snow::Error>,
    ) -> Result<T, SecureError> {
        let state = self.state.as_mut().ok_or(SecureError::Poisoned)?;
        match f(state) {
            Ok(v) => Ok(v),
            Err(e) => {
                self.state = None; // discard: no retry with the same state
                Err(e.into())
            }
        }
    }

    /// The next handshake message, carrying `payload` (encrypted once the pattern allows it).
    pub fn write_message(&mut self, payload: &[u8]) -> Result<Vec<u8>, SecureError> {
        if payload.len() > MAX_PAYLOAD_LEN {
            self.state = None;
            return Err(SecureError::TooLarge);
        }
        let mut buf = vec![0u8; MAX_MESSAGE_LEN];
        let n = self.with_state(|s| s.write_message(payload, &mut buf))?;
        buf.truncate(n);
        Ok(buf)
    }

    /// Reads the peer's handshake message and returns its payload.
    pub fn read_message(&mut self, message: &[u8]) -> Result<Vec<u8>, SecureError> {
        if message.len() > MAX_MESSAGE_LEN {
            self.state = None;
            return Err(SecureError::TooLarge);
        }
        let mut buf = vec![0u8; MAX_MESSAGE_LEN];
        // A malformed incoming message (snow: Input, e.g. too short) is the peer's fault: Rejected.
        let n = self
            .with_state(|s| s.read_message(message, &mut buf))
            .map_err(incoming)?;
        buf.truncate(n);
        Ok(buf)
    }

    pub fn is_finished(&self) -> bool {
        self.state
            .as_ref()
            .is_some_and(|s| s.is_handshake_finished())
    }

    pub fn is_poisoned(&self) -> bool {
        self.state.is_none()
    }

    /// The peer's static public key once the handshake has delivered it.
    pub fn peer_static(&self) -> Option<[u8; KEY_LEN]> {
        self.state
            .as_ref()?
            .get_remote_static()
            .and_then(|k| k.try_into().ok())
    }

    /// The handshake hash, identical on both sides of a successful handshake (channel binding).
    pub fn handshake_hash(&self) -> Option<Vec<u8>> {
        Some(self.state.as_ref()?.get_handshake_hash().to_vec())
    }

    /// The transport session; only after the last handshake message.
    pub fn into_session(mut self) -> Result<Session, SecureError> {
        let state = self.state.take().ok_or(SecureError::Poisoned)?;
        if !state.is_handshake_finished() {
            return Err(SecureError::NotFinished);
        }
        Ok(Session {
            state: Some(state.into_transport_mode()?),
        })
    }
}

/// Record protection after the handshake: one message per LF1 record, in order, each way.
/// A record that fails to open poisons the session, matching LF1's fail-closed rule (a lost or
/// altered record fails the link; ADR-0004).
pub struct Session {
    state: Option<TransportState>,
}

impl Session {
    fn with_state<T>(
        &mut self,
        f: impl FnOnce(&mut TransportState) -> Result<T, snow::Error>,
    ) -> Result<T, SecureError> {
        let state = self.state.as_mut().ok_or(SecureError::Poisoned)?;
        match f(state) {
            Ok(v) => Ok(v),
            Err(e) => {
                self.state = None;
                Err(e.into())
            }
        }
    }

    /// Protects one outgoing record (at most [`MAX_PAYLOAD_LEN`] bytes).
    pub fn seal(&mut self, plaintext: &[u8]) -> Result<Vec<u8>, SecureError> {
        if plaintext.len() > MAX_PAYLOAD_LEN {
            return Err(SecureError::TooLarge); // nothing was consumed: the session stays usable
        }
        let mut buf = vec![0u8; plaintext.len() + TAG_LEN];
        let n = self.with_state(|s| s.write_message(plaintext, &mut buf))?;
        buf.truncate(n);
        Ok(buf)
    }

    /// Opens the next incoming record; any failure ends the session.
    pub fn open(&mut self, ciphertext: &[u8]) -> Result<Vec<u8>, SecureError> {
        if ciphertext.len() > MAX_MESSAGE_LEN || ciphertext.len() < TAG_LEN {
            self.state = None;
            return Err(SecureError::Rejected);
        }
        let mut buf = vec![0u8; ciphertext.len()];
        let n = self
            .with_state(|s| s.read_message(ciphertext, &mut buf))
            .map_err(incoming)?;
        buf.truncate(n);
        Ok(buf)
    }

    pub fn is_poisoned(&self) -> bool {
        self.state.is_none()
    }
}

#[cfg(test)]
mod tests;
