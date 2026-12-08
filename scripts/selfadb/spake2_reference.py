#!/usr/bin/env python3
"""Independent reference for the SPAKE2 vector pinned in apps/android/selfadb (Spake2VectorTest).

Re-implements BoringSSL's SPAKE2 (crypto/curve25519/spake25519.cc: SPAKE2_generate_msg / SPAKE2_process_msg, the
password-scalar hack on) with plain Python integers and the textbook edwards25519 formulas (the ed25519.py reference
of Bernstein et al.), sharing no code with the Kotlin port (which uses EdDSA-Java's ref10 arithmetic). Prints the
messages and key; with --check, compares them with the constants in Spake2VectorTest.kt and exits 1 on a mismatch.
Usage: python3 -I scripts/selfadb/spake2_reference.py [--check]
"""
import hashlib
import pathlib
import re
import sys

q = 2**255 - 19
l = 2**252 + 27742317777372353535851937790883648493
d = -121665 * pow(121666, q - 2, q) % q
I = pow(2, (q - 1) // 4, q)


def xrecover(y):
    xx = (y * y - 1) * pow(d * y * y + 1, q - 2, q)
    x = pow(xx, (q + 3) // 8, q)
    if (x * x - xx) % q != 0:
        x = (x * I) % q
    if x % 2 != 0:
        x = q - x
    return x


By = 4 * pow(5, q - 2, q) % q
B = (xrecover(By) % q, By % q)


def add(P, Q):
    x1, y1 = P
    x2, y2 = Q
    x3 = (x1 * y2 + x2 * y1) * pow(1 + d * x1 * x2 * y1 * y2, q - 2, q)
    y3 = (y1 * y2 + x1 * x2) * pow(1 - d * x1 * x2 * y1 * y2, q - 2, q)
    return (x3 % q, y3 % q)


def mul(P, e):
    R = (0, 1)
    while e:
        if e & 1:
            R = add(R, P)
        P = add(P, P)
        e >>= 1
    return R


def encode(P):
    x, y = P
    v = y | ((x & 1) << 255)
    return v.to_bytes(32, "little")


def decode(s):
    v = int.from_bytes(s, "little")
    y = v & ((1 << 255) - 1)
    xx = (y * y - 1) * pow(d * y * y + 1, q - 2, q) % q
    x = pow(xx, (q + 3) // 8, q)
    if (x * x - xx) % q != 0:
        x = (x * I) % q
    if (x * x - xx) % q != 0:
        raise ValueError("not on curve")
    if (x & 1) != (v >> 255):
        x = q - x
    return (x, y)


def lp(data):
    return len(data).to_bytes(8, "little") + data


M = decode(bytes.fromhex("5ada7e4bf6ddd9adb6626d32131c6b5c51a1e347a3478f53cfcf441b88eed12e"))
N = decode(bytes.fromhex("10e3df0ae37d8e7a99b5fe74b44672103dbddcbd06af680d71329a11693bc778"))


class FixedRandom:
    """Spake2VectorTest.FixedRandom: SHA-512 chain from the seed."""

    def __init__(self, seed):
        self.block = hashlib.sha512(seed.encode()).digest()

    def next_bytes(self, n):
        out = b""
        while len(out) < n:
            k = min(len(self.block), n - len(out))
            out += self.block[:k]
            self.block = hashlib.sha512(self.block).digest()
        return out


def password_scalar(password):
    w = int.from_bytes(hashlib.sha512(password).digest(), "little") % l
    order = l
    for bit in range(3):
        if (w >> bit) & 1:
            w += order
        order *= 2
    assert w % 8 == 0 and w < 8 * l
    return w


def generate(role, password, rnd):
    x = (int.from_bytes(rnd.next_bytes(64), "little") % l) << 3
    x &= (1 << 256) - 1
    w = password_scalar(password)
    mask = mul(M if role == "alice" else N, w)
    return x, w, encode(add(mul(B, x), mask))


def process(role, x, w, password, my_msg, their_msg, my_name, their_name):
    Qstar = decode(their_msg)
    peer_mask = mul(N if role == "alice" else M, w)
    neg = ((q - peer_mask[0]) % q, peer_mask[1])
    K = encode(mul(add(Qstar, neg), x))
    h = hashlib.sha512()
    if role == "alice":
        parts = [my_name, their_name, my_msg, their_msg]
    else:
        parts = [their_name, my_name, their_msg, my_msg]
    for p in parts + [K, hashlib.sha512(password).digest()]:
        h.update(lp(p))
    return h.digest()


def main():
    client, server = b"adb pair client\0", b"adb pair server\0"
    password = b"482913" + bytes((0xA0 + i) & 0xFF for i in range(64))
    xa, wa, ma = generate("alice", password, FixedRandom("alice"))
    xb, wb, mb = generate("bob", password, FixedRandom("bob"))
    ka = process("alice", xa, wa, password, ma, mb, client, server)
    kb = process("bob", xb, wb, password, mb, ma, server, client)
    assert ka == kb, "reference sides disagree"
    got = {"ALICE_MSG": ma.hex(), "BOB_MSG": mb.hex(), "KEY": ka.hex()}
    for k, v in got.items():
        print(f"{k}={v}")
    if "--check" in sys.argv:
        root = pathlib.Path(__file__).resolve().parents[2]
        kt = (root / "apps/android/selfadb/src/test/kotlin/com/example/simcompanion/selfadb/Spake2VectorTest.kt").read_text()
        pinned = dict(re.findall(r'const val (ALICE_MSG|BOB_MSG|KEY) =\s*"([0-9a-f]+)"', kt))
        if pinned != got:
            print("MISMATCH with Spake2VectorTest.kt:", pinned)
            return 1
        print("OK: Spake2VectorTest.kt constants equal the independent reference")
    return 0


if __name__ == "__main__":
    sys.exit(main())
