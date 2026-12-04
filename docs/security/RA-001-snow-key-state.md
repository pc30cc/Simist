# RA-001 — Accepted risk: `snow` does not wipe its own key state

- **Status: ACCEPTED, LIMITED** by the owner on 2026-12-04 (DECISIONS D19 item 3) for **continued development and
  internal testing only**. Not accepted for a public release, a store build, a closed pilot or any test with people
  outside the project, and not for unlimited use of the current version.
- **This is an accepted exception, not a fixed defect and not a passed test.** ADR-0005 item 5 stays "done where our
  code reaches"; the part inside `snow` is open (Trail of Bits TOB-SNOW-8, unresolved in the 2024-03-29 fix review;
  upstream issue mcginty/snow#203, open).
- **Follow-up owner:** the integration lead (the coordinating Claude Code session) tracks upstream and keeps this
  record current; the project owner decides any extension. **Next review: 2027-01-04**, then monthly while open, and
  in any case **before the first test with outside users** (spec §07 G4 usability pilot or Phase G closed pilot),
  whichever comes first. At that point the exception ends unless the exit condition below is met or the owner
  renews it in writing for a stated scope.

## 1. What is in use (packages/secure-session, Cargo.lock)
| Component | Exact version | Role |
|---|---|---|
| `snow` | **=0.10.3** (crates.io checksum `9cdc2f45…c42f`), `default-features = false`, features `default-resolver`, `use-chacha20poly1305`, `use-sha2`, `use-curve25519`, `use-getrandom`, `std` | Noise state machine: `Noise_XKpsk3_25519_ChaChaPoly_SHA256` (PAIRING), `Noise_KK_25519_ChaChaPoly_SHA256` (RECONNECT; also the proposed L2CAP channel sessions of ADR-0008) |
| Crypto provider | snow's built-in `DefaultResolver` (pure Rust, RustCrypto): `chacha20poly1305` 0.11.0 (`chacha20` 0.10.2, `poly1305` 0.9.1), `sha2` 0.11.3, `curve25519-dalek` 5.1.0 (snow's own `Dh25519` over `MontgomeryPoint`), randomness from `getrandom` (the OS generator) | AEAD, hash/HKDF, X25519, ephemeral keys |
| `zeroize` | =1.9.2 (`alloc`) | used **only by our wrapper**; `cargo tree -e features -i zeroize` (2026-12-04) shows no other crate in the tree enabling it: none of `snow`, `chacha20`, `poly1305`, `sha2`, `curve25519-dalek` is built with a zeroize feature |
| `uniffi` | =0.33.0 (`macro-scaffolding`) | Kotlin (JNA 5.19.1) and Swift bindings |
| Rust | 1.97.0 | toolchain (docs/toolchain-lock.md) |

## 2. What `snow` 0.10.3 leaves in memory (read from its source, 2026-12-04)
`snow` 0.10.3 contains no `zeroize` code and no `Drop` that clears memory (`grep -rn "zeroize\|impl Drop"` over
`src/`: nothing). Dropping or freeing these structures returns their memory to the allocator unchanged:
| Structure (file) | Secret it holds | Created / last needed |
|---|---|---|
| `HandshakeState.s` → `Dh25519 { privkey: [u8; 32] }` (handshakestate.rs, resolvers/default.rs) | a copy of the phone's **static private key** | built for every PAIRING and RECONNECT handshake; last needed at the handshake's last DH (KK: message 2; XKpsk3: message 3) |
| `HandshakeState.e` → `Dh25519` | the **ephemeral private key** of that handshake | same handshake; last needed at its last DH |
| `HandshakeState.psks: [Option<[u8; 32]>; 10]` | a copy of the pairing **PSK** (PAIRING only) | set when the PAIRING starts; last needed at message 3 |
| `SymmetricStateData { ck, h, cipher_key }` and `SymmetricStateCheckpoint` (symmetricstate.rs) | the **chaining key**, the handshake-phase **cipher key** (an extra copy, upstream comment "not ideal to store an extra copy of the key") and checkpoints of both | through the handshake; last needed at the split |
| `SymmetricState.cipherstate` → `CipherChaChaPoly { key }` | handshake-phase AEAD key | through the handshake |
| `CipherStates` → two `CipherChaChaPoly { key }`, moved into `TransportState` (transportstate.rs) | the session's two **transport keys** (send, receive) | from the split to the end of the session (link loss, error, stop, unpair) |
| Stack temporaries: HKDF outputs and `temp_key`, HMAC `inner_output` (types.rs, symmetricstate.rs), the DH output `dh_out` (handshakestate.rs), split outputs | derived secrets | the call that makes them |
| Inside the providers: the per-call `ChaCha20Poly1305` instance and ChaCha state, SHA-256 states holding HMAC pads of the chaining key, `curve25519-dalek` scalar temporaries | key-derived state | the call that makes them |

`TransportState::rekey_*` overwrites the cipher key in place, but this project does not call it, and an overwrite in
place is not a wipe of the earlier copies listed above (decision D19 item 4).

## 3. Our own wiping, and its limits (as of `main`, 2026-12-04)
Done and tested (TEST_RESULTS #118, #119; mutants K13, K18, K19, S14, S22):
- The Rust wrapper copies every private key and PSK it is given into `Zeroizing` buffers and wipes the generated key
  pair's private half after copying it out (`secret_copies_are_exact_and_wiped_on_drop`).
- Kotlin zeroes its own `ByteArray` copies (`fill(0)`): the QR payload after encoding, decode buffers on every path,
  the window's PSK bytes once the bootstrap holds its copy, the PSK passed to a handshake (`finally`), the sealed
  record's plaintext after sealing/opening, the replaced trust record on unpair or a new pairing.
- Swift zeroes its own `[UInt8]` / `Data` copies in place (`resetBytes`): the scanned payload, the Base32 failure paths,
  the generated key pair, the PSK passed to a handshake, the Keychain write buffer.
- Each session's keys stay inside the Rust object: Kotlin and Swift only call `seal`/`open`; no transport key crosses the
  FFI. When a session ends (link loss, error, stop, unpair, authentication failure) the driver closes it exactly once,
  which frees the Rust object at once rather than at garbage collection or ARC. **Freeing is not wiping**: it only
  makes early reuse of that memory more likely.

Not reachable by our code (residual besides `snow`): buffers UniFFI and JNA allocate and free without wiping (a key
passed in is copied into a `RustBuffer`; a generated private key returned to Kotlin/Swift passes through one);
copies made by the runtimes (immutable `String`s such as the QR text, objects moved by the JVM's collector, Swift
copy-on-write, the `CFData` the Keychain returns).

Key lifetime in our own memory (D19 item 4): until this round each app held its **static private key** in memory for
the whole life of the process (gateway: `TrustRecord` + `GatewayNoiseKeyring`; iPhone: `TrustRecord` +
`CompanionNoiseKeyring`). Since commit 6c7285f (host-tested, not yet on the phones) neither app holds it between
handshakes: the keyrings take a key source; for each handshake the gateway opens the sealed record
(`TrustStore.localPrivateKey`) and the iPhone reads the Keychain item (`KeychainTrustStore.localPrivateKey`), the loaded
record is erased at once, and the keyring zeroes its copy as soon as the handshake object exists (`withLocalKey` /
`defer resetBytes`). A change of the stored pairing (pair, unpair) loads, changes, saves and erases the record in one
call (`updatePeer`); the pairing objects keep only the public keys. If the stored key can no longer be read while the
app runs, the handshake is refused instead of going on with a key kept in memory. Tests:
`eachHandshakeReadsThePrivateKeyOnceAndTheKeyringZeroesThatCopy`, `aPrivateKeyThatCannotBeReadRefusesTheHandshake`,
`theStoredPrivateKeyIsReadPerUseAndOnlyForTheExpectedPublicKey`, `aPeerIsStoredAndForgottenThroughTheStoreWithoutKeepingTheRecord`.
This shortens the time **our** copy exists to one handshake setup; it does not remove the copies the binding makes or
the copy `snow` keeps in each handshake and drops unwiped (section 2), and the Keychain's returned `CFData` and the
JVM's own copies are outside it.

## 4. Who can use what is left (this replaces the earlier blanket sentence)
ADR-0005 item 5 used to say that an attacker who can read the app's memory "can also read the stored static key from
the running app". That is too broad. The cases differ:
1. **Limited or momentary memory access** (one read of the process memory through a bug, a crash or heap dump, a
   forensic snapshot of an unlocked phone, a short debugger attachment on a debug build). Without the residual, such a
   read would find only the secrets alive at that moment. **With the residual it can also find leftovers in freed
   memory**: transport and ephemeral keys of earlier sessions (enough to decrypt those sessions' Bluetooth traffic if
   the attacker also recorded it), the chaining keys, and the copy of the static private key `snow` makes for every
   handshake (enough to impersonate this phone to its paired peer until the pairing is removed). An old pairing PSK
   gives nothing: its window is consumed or closed, and the PSK alone does not decrypt any session. This is the case
   the exception is about.
2. **Full and continuous control of the app's process** (code running inside the app, a rooted phone, a debugger on a
   build that allows it). Such an attacker needs no leftovers: it can call the same code the app calls, read live
   keys, open the sealed record through the Keystore or read the Keychain item as the app does, and send commands over
   the live authenticated session. Wiping would not change this; the defences are the OS sandbox, release builds that
   cannot be debugged, no root, and removing the pairing (revocation).
3. **Session keys** (ephemeral keys, chaining keys, transport keys): short-lived by design and replaced by every new
   handshake; each session has forward secrecy through its ephemeral DH. The residual is that they may outlive the
   session in freed memory.
4. **Stored pairing keys** (the static key pair and the peer's public key). At rest: gateway, AES-256-GCM sealed under
   a non-exportable Keystore key (TEE on the SM-A185N, no StrongBox) in `no_backup/`; iPhone, a Keychain item
   `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` bound to the install (D15, TR #113, #121). An attacker with only
   the files or a backup cannot open them. In use, the private key must be in the app's memory as raw bytes, because
   `snow` computes X25519 itself; that is where the residual and the lifetime of our own copy matter.
5. **Keys that really stay inside the Keystore or a similar store**: the gateway's AES wrapping key never enters the
   app's memory and cannot be exported, even under case 2 (it can then be *used* through the Keystore while the
   attacker controls the process, but not taken away); the iPhone's Data Protection class keys likewise. **The
   residual does not touch these keys at all.**

## 5. Mitigations in place
- No transport key crosses the FFI; each session object is closed at the session's end; handshake objects are closed
  on failure (section 3).
- Short secrets by design: a fresh handshake (new ephemeral keys) for every connection; the pairing PSK is 32 random
  bytes from the OS generator, single use, 120 s, five failures at most (ADR-0007, TR #118).
- Stored keys sealed by the Keystore / held by the Keychain, not in backups (allowBackup=false, data-extraction rules
  exclude everything, `ThisDeviceOnly`, install binding); the QR screen is `FLAG_SECURE`.
- No key, PSK or QR text in any log (tested; leak checks in every device run).
- Unpair removes the pairing at once and closes the session (TR #122 R8); the next pairing makes new keys.
- This round: our copy of the static private key lives only for a handshake setup (section 3, 6c7285f); a session older
  than one hour is renewed by a new RECONNECT handshake when nothing uses it (LINK.md §5.1 "Session lifetime",
  e6ab944; deferred while a call or operation runs). Neither is a wipe of `snow`'s freed copies: they shorten how long
  one set of keys is in use and referenced by our code.
- The device evidence so far comes from debug builds on the owner's two phones only; no store or public build exists.

## 6. Exit condition, fallback, and status of this round
- **Exit condition (the exception closes):** a `snow` release (or a reviewed patch we carry, below) in which the
  private keys of `Dh25519`, the PSKs, the chaining key and cipher keys of `SymmetricState` and its checkpoints, and the
  keys of `CipherState` / `TransportState` are wiped when dropped (`Zeroize` / `ZeroizeOnDrop`), adopted here with the
  usual steps: lock bump, `cargo deny`, a review of the diff against TOB-SNOW-8, every vector and interop test, and a
  host test that shows no fixture key left in freed memory (a test allocator that scans blocks on free).
- **Upstream status (read 2026-12-04):** mcginty/snow#203 "Add Zeroize/ZeroizeOnDrop to TransportState and
  CipherState", opened 2026-03-02, **open**, no linked pull request; the maintainer wrote on 2026-04-21 that it is
  worth implementing and on 2026-12-01 "it is planned! I am addressing these next." A third party's fork commit
  (766961a, "Zeroize secret key material on drop (mcginty#203)", 2026-07-24) is not a pull request and is not reviewed.
  crates.io: 0.10.3 (2026-12-01) is the newest version; no release after it mentions zeroization.
- **Fallback if upstream is not ready by the review date:** (a) carry a minimal patch of `snow` 0.10.3 in this
  repository (`[patch.crates-io]`, our own reviewed diff: `ZeroizeOnDrop` on the structures of section 2, the
  provider crates' `zeroize` features where they exist), tested as above, and submitted upstream; (b) if a patch is
  not acceptable, evaluate another maintained Noise implementation that wipes its state (for example `clatter`, named
  in the upstream issue) in a new ADR with its own audit and interop review; (c) until (a) or (b) is in, no test with
  outside users starts (the exception does not extend by itself).
- **This round's changes for D19 item 4:** see BACKLOG B02 "Key lifetime" and TEST_RESULTS for their state; they are
  host-tested first and reach the phones only in a run agreed with the owner.

## 7. G1 and this exception
G1's own criteria (spec §07: physical bidirectional data evidence plus interoperability and security tests) are
assessed in docs/GATES.md. This exception is listed there **separately** from the passed tests: it is accepted for
internal development and testing, it is not resolved, and it ends at the review date or before outside users.
