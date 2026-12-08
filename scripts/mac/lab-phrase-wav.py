#!/usr/bin/env python3
"""LAB-001's synthetic test phrase as a looped mono WAV, for line C (or a loudspeaker next to it) to play during H3.

A port of labhelper SynthPhrase with its default seed: 12 segments of 120 ms at 16 kHz, then 300 ms of silence,
repeated. Tones only: no speech, nothing recorded. The phrase's frequencies (the codeword) are pinned below and in
SynthPhraseTest (Kotlin), so the two cannot drift apart unnoticed.

Usage: lab-phrase-wav.py OUT.wav [SECONDS]   (default 60)
       lab-phrase-wav.py --self-test
"""
import io
import math
import struct
import sys
import wave

RATE, SEG_MS, SEED, GAP_MS = 16000, 120, 0x5134C0DE, 300
PALETTE = [620.0, 790.0, 980.0, 1200.0, 1450.0, 1720.0, 2050.0, 2400.0]
# SynthPhrase(seed = DEFAULT_SEED).segments, as SynthPhraseTest pins them.
CODEWORD = [1720, 790, 620, 2400, 1200, 2050, 790, 2400, 790, 980, 620, 790]


def segments(seed=SEED, n=12):
    """The per-segment frequencies: the same 48-bit LCG as SynthPhrase, never one frequency twice in a row."""
    s, prev, out = seed & 0xFFFFFFFFFFFF, -1, []
    for _ in range(n):
        while True:
            s = (s * 0x5DEECE66D + 0xB) & 0xFFFFFFFFFFFF
            idx = (s >> 16) % len(PALETTE)
            if idx != prev:
                break
        prev = idx
        out.append(PALETTE[idx])
    return out


def phrase(amplitude=20000.0):
    """One phrase as 16-bit sample values, with SynthPhrase's linear fades over 10 % of each segment's edges."""
    seg = RATE * SEG_MS // 1000
    fade = max(1, int(seg * 0.1))
    out = []
    for f in segments():
        for j in range(seg):
            a = amplitude
            if j < fade:
                a *= j / fade
            if j >= seg - fade:
                a *= (seg - 1 - j) / fade
            out.append(int(a * math.sin(2 * math.pi * f * j / RATE)))
    return out


def write_wav(out, seconds):
    one = phrase() + [0] * (RATE * GAP_MS // 1000)
    total = int(RATE * seconds)
    pcm = (one * (total // len(one) + 1))[:total]
    with wave.open(out, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(struct.pack("<%dh" % len(pcm), *pcm))
    return len(pcm)


def goertzel_power(x, f):
    k = 2 * math.cos(2 * math.pi * f / RATE)
    s1 = s2 = 0.0
    for v in x:
        s1, s2 = v + k * s1 - s2, s1
    return s1 * s1 + s2 * s2 - k * s1 * s2


def self_test():
    fails = []
    if [int(f) for f in segments()] != CODEWORD:
        fails.append("the codeword differs from SynthPhrase's")
    buf = io.BytesIO()
    n = write_wav(buf, 3)
    buf.seek(0)
    with wave.open(buf, "rb") as w:
        if (w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes()) != (1, 2, RATE, n) or n != 3 * RATE:
            fails.append("WAV format or length")
        pcm = struct.unpack("<%dh" % n, w.readframes(n))
    seg = RATE * SEG_MS // 1000
    for i, f in enumerate(CODEWORD):  # each segment's own tone dominates the rest of the palette
        x = pcm[i * seg:(i + 1) * seg]
        powers = {p: goertzel_power(x, p) for p in PALETTE}
        if max(powers, key=powers.get) != f:
            fails.append(f"segment {i} is not {f} Hz")
    gap = pcm[12 * seg:12 * seg + RATE * GAP_MS // 1000]
    if any(gap) or pcm[len(phrase()) + len(gap):][:seg] != pcm[:seg]:
        fails.append("the gap is not silent or the phrase does not repeat")
    for f in fails:
        print("SELF-TEST FAIL:", f)
    if not fails:
        print("lab-phrase-wav self-test: OK")
    return 1 if fails else 0


def main(argv):
    if argv[1:] == ["--self-test"]:
        return self_test()
    if not 2 <= len(argv) <= 3 or argv[1].startswith("-"):
        print(__doc__)
        return 2
    seconds = float(argv[2]) if len(argv) == 3 else 60.0
    write_wav(argv[1], seconds)
    print("segments Hz:", " ".join(str(int(f)) for f in segments()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
