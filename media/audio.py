# /// script
# requires-python = ">=3.11"
# dependencies = [
#   "kokoro-onnx>=0.4.9",
#   "numpy>=2.0",
#   "scipy>=1.14",
#   "soundfile>=0.13",
# ]
# ///
"""Generate voiceover (Kokoro ONNX), procedural music, and SFX for Twin launch media."""

from __future__ import annotations

import json
import re
import urllib.request
from pathlib import Path

import numpy as np
import soundfile as sf
from kokoro_onnx import Kokoro
from scipy.signal import butter, resample_poly, sosfilt

ROOT = Path(__file__).resolve().parent
AUDIO = ROOT / "public" / "audio"
VO_DIR = AUDIO / "vo"
SFX_DIR = AUDIO / "sfx"
CACHE = Path.home() / ".cache" / "kokoro"
MODEL = CACHE / "kokoro-v1.0.onnx"
VOICES = CACHE / "voices-v1.0.bin"
RELEASE = "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0"

SR = 48_000
VOICE_BLEND = (("af_heart", 0.55), ("af_sarah", 0.45))
LANG = "en-us"
SPEED = 1.05

# Natural spoken pronunciations for acronyms and CLI terms.
SAY = [
    (r"\bmacOS\b", "mac O S"),
    (r"\biOS\b", "eye O S"),
    (r"\bmDNS\b", "M D N S"),
    (r"\bADB\b", "A D B"),
    (r"\bSDK\b", "S D K"),
    (r"\bCLI\b", "C L eye"),
    (r"\bQR\b", "Q R"),
    (r"\bPNG\b", "P N G"),
    (r"\bMP4\b", "M P 4"),
    (r"\bFPS\b", "F P S"),
    (r"\bH\.264\b", "H two sixty four"),
    (r"\bUSB\b", "U S B"),
    (r"\bPR\b", "P R"),
    (r"\btwin iPhone UI\b", "twin iPhone U eye"),
    (r"\bUI\b", "U eye"),
]


def spoken(text: str) -> str:
    for pat, rep in SAY:
        text = re.sub(pat, rep, text)
    return text


def ensure_models() -> None:
    CACHE.mkdir(parents=True, exist_ok=True)
    for path, name in [(MODEL, "kokoro-v1.0.onnx"), (VOICES, "voices-v1.0.bin")]:
        if not path.exists():
            print(f"Downloading {name}...")
            urllib.request.urlretrieve(f"{RELEASE}/{name}", path)


def lp(x: np.ndarray, cutoff: float, order: int = 3) -> np.ndarray:
    sos = butter(order, min(cutoff / (SR * 0.5), 0.99), btype="low", output="sos")
    return sosfilt(sos, x, axis=0)


def hp(x: np.ndarray, cutoff: float, order: int = 2) -> np.ndarray:
    sos = butter(order, max(cutoff / (SR * 0.5), 1e-4), btype="high", output="sos")
    return sosfilt(sos, x, axis=0)


def bp(x: np.ndarray, lo: float, hi: float, order: int = 2) -> np.ndarray:
    sos = butter(order, [lo / (SR * 0.5), min(hi / (SR * 0.5), 0.99)], btype="band", output="sos")
    return sosfilt(sos, x, axis=0)


def midi(n: float) -> float:
    return 440.0 * (2.0 ** ((n - 69.0) / 12.0))


def stereo(x: np.ndarray, pan: float = 0.0) -> np.ndarray:
    l = np.cos((pan + 1) * np.pi * 0.25)
    r = np.sin((pan + 1) * np.pi * 0.25)
    return np.stack([x * l, x * r], axis=-1)


def reverb(sig: np.ndarray, mix: float = 0.22) -> np.ndarray:
    out = np.zeros_like(sig)
    for delay_ms, gain in [(23, 0.34), (41, 0.26), (67, 0.20), (109, 0.14), (163, 0.09)]:
        d = int(delay_ms * SR / 1000)
        if d < len(sig):
            out[d:, 0] += sig[:-d, 1] * gain
            out[d:, 1] += sig[:-d, 0] * gain
    out = lp(out, 4400, 2)
    return sig * (1 - mix) + out * mix


def save_wav(path: Path, data: np.ndarray, sr: int = SR) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    peak = np.max(np.abs(data))
    if peak > 0.96:
        data = data * (0.96 / peak)
    sf.write(path, data.astype(np.float32), sr, subtype="PCM_16")


def load_voice_vector() -> np.ndarray:
    bank = np.load(VOICES)
    vec = sum(weight * bank[name] for name, weight in VOICE_BLEND)
    return vec.astype(np.float32)


def synth_phrase(kokoro: Kokoro, voice_vec: np.ndarray, text: str) -> tuple[np.ndarray, int]:
    """Synthesize a line cleanly at 48 kHz with crisp brand pauses (`||` = 280ms, `|` = 180ms)."""
    tokens = re.split(r"\s*(\|\||\|)\s*", text.strip())
    chunks: list[np.ndarray] = []
    for tok in tokens:
        if not tok:
            continue
        if tok == "||":
            chunks.append(np.zeros(int(0.28 * SR), dtype=np.float32))
            continue
        if tok == "|":
            chunks.append(np.zeros(int(0.18 * SR), dtype=np.float32))
            continue
        say = spoken(tok)
        part_speed = SPEED * 0.96 if len(say.split()) <= 2 else SPEED
        samples, src_sr = kokoro.create(say, voice=voice_vec, speed=part_speed, lang=LANG)
        nz = np.flatnonzero(np.abs(samples) > 0.008)
        if len(nz):
            samples = samples[max(0, nz[0] - int(0.03 * src_sr)) : min(len(samples), nz[-1] + int(0.08 * src_sr))]
        up = resample_poly(samples, SR, src_sr).astype(np.float32)
        chunks.append(up)
    joined = np.concatenate(chunks) if chunks else np.zeros(int(0.1 * SR), dtype=np.float32)
    return joined, SR


def build_vo() -> dict[str, dict]:
    ensure_models()
    kokoro = Kokoro(str(MODEL), str(VOICES))
    voice_vec = load_voice_vector()
    lines = json.loads((ROOT / "src" / "narration.json").read_text())
    meta: dict[str, dict] = {}
    VO_DIR.mkdir(parents=True, exist_ok=True)
    for key, text in lines.items():
        samples, sr = synth_phrase(kokoro, voice_vec, text)
        # Clean 70 Hz high-pass + distortion-free peak normalization
        samples = hp(samples, 70.0, 2).astype(np.float32)
        peak = float(np.max(np.abs(samples)))
        if peak > 1e-6:
            samples = samples * (0.90 / peak)
        out = VO_DIR / f"{key}.wav"
        save_wav(out, samples, sr)
        dur = len(samples) / sr
        clean_text = re.sub(r"\s*\|\|?\s*", " ", text).strip()
        meta[key] = {"duration": round(dur, 3), "text": clean_text}
        print(f"  vo  {key:18s}  {dur:5.2f}s")
    (ROOT / "src" / "vo.json").write_text(json.dumps(meta, indent=2) + "\n")
    return meta


def supersaw(freq: float, dur: float, detune: float = 0.0038) -> np.ndarray:
    t = np.arange(int(dur * SR)) / SR
    acc = np.zeros_like(t)
    for d in (-detune, -detune * 0.4, 0.0, detune * 0.4, detune):
        phase = (t * freq * (1 + d)) % 1.0
        acc += 2 * phase - 1
    return acc / 5.0


def soft_pad(notes: list[int], dur: float) -> np.ndarray:
    n = int(dur * SR)
    t = np.arange(n) / SR
    acc = np.zeros((n, 2))
    for i, m in enumerate(notes):
        f = midi(m)
        w = np.sin(2 * np.pi * f * t) * 0.56 + np.sin(2 * np.pi * f * 2 * t) * 0.14 + supersaw(f, dur, 0.0022) * 0.24
        pan = -0.35 + 0.7 * (i / max(1, len(notes) - 1))
        acc += stereo(w, pan)
    env = np.minimum(t / 0.32, 1.0) * np.minimum((dur - t) / 0.48, 1.0)
    return lp(acc / len(notes) * env[:, None], 1500, 3)


def pluck(m: int, dur: float, bright: float = 2900.0) -> np.ndarray:
    n = int(dur * SR)
    t = np.arange(n) / SR
    f = midi(m)
    body = np.sin(2 * np.pi * f * t) * 0.65 + np.sin(2 * np.pi * f * 2 * t) * 0.24 + np.sin(2 * np.pi * f * 3 * t) * 0.08
    env = np.minimum(t / 0.004, 1.0) * np.exp(-t * 5.2)
    return lp(body * env, bright, 2)


def kick(dur: float = 0.24) -> np.ndarray:
    n = int(dur * SR)
    t = np.arange(n) / SR
    f = 46.0 + 108.0 * np.exp(-t * 36.0)
    phase = 2 * np.pi * np.cumsum(f) / SR
    click = np.exp(-t * 200.0) * 0.22
    return (np.sin(phase) * np.exp(-t * 11.5) + click) * 0.65


def hat(rng: np.random.Generator, dur: float = 0.045, amp: float = 0.10) -> np.ndarray:
    n = int(dur * SR)
    t = np.arange(n) / SR
    noise = rng.standard_normal(n)
    return hp(noise, 7800, 2) * np.exp(-t * 62.0) * amp


def bass_note(m: int, dur: float) -> np.ndarray:
    n = int(dur * SR)
    t = np.arange(n) / SR
    f = midi(m)
    w = np.sin(2 * np.pi * f * t) * 0.72 + supersaw(f, dur, 0.0018) * 0.28
    env = np.minimum(t / 0.012, 1.0) * np.exp(-t * 2.0) * np.minimum((dur - t) / 0.03, 1.0)
    return lp(w * env, 400, 3)


def add_at(buf: np.ndarray, sig: np.ndarray, sec: float, gain: float = 1.0) -> None:
    i = int(sec * SR)
    if i >= len(buf):
        return
    k = min(len(sig), len(buf) - i)
    if sig.ndim == 1:
        buf[i : i + k, 0] += sig[:k] * gain
        buf[i : i + k, 1] += sig[:k] * gain
    else:
        buf[i : i + k] += sig[:k] * gain


def build_music(path: Path, total_sec: float, bpm: float, energetic: bool) -> None:
    """Crisp, modern electronic underscore in E minor / G major (brighter & sleeker for Twin)."""
    rng = np.random.default_rng(74 if energetic else 174)
    beat = 60.0 / bpm
    bar = beat * 4
    n = int(total_sec * SR)
    buf = np.zeros((n, 2), dtype=np.float64)

    # Em9 -> Cmaj9 -> Gmaj9 -> Dsus2 (warm, modern hardware-launch harmony)
    chords = [
        ([52, 59, 62, 66, 67], 40),  # Em9
        ([48, 55, 59, 62, 64], 36),  # Cmaj9
        ([55, 62, 66, 69, 71], 43),  # Gmaj9
        ([50, 57, 62, 64, 69], 38),  # Dsus2
    ]
    arps = [
        [64, 67, 71, 74, 71, 67, 74, 76],
        [64, 67, 71, 74, 76, 71, 67, 64],
        [67, 71, 74, 78, 74, 71, 78, 79],
        [66, 69, 74, 76, 74, 69, 66, 69],
    ]

    k_samp = kick()
    t = 0.0
    bar_idx = 0
    while t < total_sec:
        chord, root = chords[bar_idx % len(chords)]
        arp = arps[bar_idx % len(arps)]
        is_drop = energetic and t >= 5.2 and t < total_sec - 4.0

        add_at(buf, soft_pad(chord, bar * 1.06), t, 0.25 if energetic else 0.20)
        add_at(buf, stereo(bass_note(root, bar * 0.94), 0.0), t, 0.34 if is_drop else 0.22)

        for s in range(8):
            at = t + s * (beat * 0.5)
            if at >= total_sec:
                break
            if is_drop or not energetic or s % 2 == 0:
                note = arp[s % len(arp)] + (12 if (is_drop and s == 7) else 0)
                pan = -0.45 if s % 2 == 0 else 0.45
                amp = (0.14 if is_drop else 0.09) if energetic else 0.075
                add_at(buf, stereo(pluck(note, beat * 0.72, 3100 if is_drop else 1850), pan), at, amp)

        if energetic:
            for b in range(4):
                at = t + b * beat
                if at >= total_sec - 3.6:
                    break
                if is_drop:
                    if b in (0, 2):
                        add_at(buf, k_samp, at, 0.38)
                    elif b == 3:
                        add_at(buf, k_samp, at + beat * 0.5, 0.20)
                    add_at(buf, stereo(hat(rng, 0.038, 0.085), 0.28), at + beat * 0.5, 1.0)
                    add_at(buf, stereo(hat(rng, 0.022, 0.045), -0.25), at + beat * 0.75, 1.0)
                elif b == 0 and t >= 1.8:
                    add_at(buf, k_samp, at, 0.20)
        else:
            if t >= 3.0 and t < total_sec - 4.0:
                add_at(buf, k_samp, t, 0.14)
                add_at(buf, stereo(hat(rng, 0.032, 0.045), 0.2), t + beat * 1.5, 1.0)
                add_at(buf, stereo(hat(rng, 0.032, 0.04), -0.2), t + beat * 3.5, 1.0)

        t += bar
        bar_idx += 1

    buf = reverb(buf, 0.24)
    tt = np.arange(n) / SR
    fade_in = np.minimum(tt / 0.8, 1.0)
    fade_out = np.minimum((total_sec - tt) / 2.4, 1.0)
    buf *= (fade_in * fade_out)[:, None]
    buf = np.tanh(buf * 1.12) * 0.72
    save_wav(path, buf)
    print(f"  mus {path.name:18s}  {total_sec:5.1f}s @ {bpm:.0f} bpm")


def build_sfx() -> None:
    rng = np.random.default_rng(7)
    SFX_DIR.mkdir(parents=True, exist_ok=True)

    # 1. Whoosh (smooth glassy air sweep)
    dur = 0.36
    n = int(dur * SR)
    t = np.arange(n) / SR
    noise = rng.standard_normal(n)
    lo_b = bp(noise, 240, 1200)
    hi_b = bp(noise, 1300, 5600)
    sweep = np.sin(np.pi * t / dur) ** 1.4
    sig = (lo_b * (1 - t / dur) + hi_b * (t / dur)) * sweep * 0.7
    save_wav(SFX_DIR / "whoosh.wav", stereo(sig, 0.0))

    # 2. Shutter / capture snap (crisp camera click)
    dur = 0.09
    n = int(dur * SR)
    t = np.arange(n) / SR
    c1 = np.sin(2 * np.pi * 2400 * t) * np.exp(-t * 140) * 0.45
    c2 = bp(rng.standard_normal(n), 2800, 8200) * np.exp(-t * 95) * 0.55
    save_wav(SFX_DIR / "shutter.wav", stereo(c1 + c2, 0.0))

    # 3. Tick (UI toggle / step)
    dur = 0.055
    n = int(dur * SR)
    t = np.arange(n) / SR
    sig = (np.sin(2 * np.pi * 1650 * t) * 0.52 + np.sin(2 * np.pi * 3300 * t) * 0.25) * np.exp(-t * 92)
    save_wav(SFX_DIR / "tick.wav", stereo(sig, 0.0))

    # 4. Shimmer (dual-tone brand reveal chord: E5 + B5 + G#5/G5)
    dur = 1.05
    n = int(dur * SR)
    t = np.arange(n) / SR
    acc = np.zeros((n, 2))
    for i, m in enumerate([64, 71, 74, 76, 79]):
        f = midi(m)
        env = np.minimum(t / 0.04, 1.0) * np.exp(-t * 2.4)
        w = np.sin(2 * np.pi * f * t) * env
        acc += stereo(w, -0.5 + 0.25 * i)
    save_wav(SFX_DIR / "shimmer.wav", reverb(acc * 0.24, 0.36))

    # 5. Impact (deep sub + soft transient)
    dur = 0.52
    n = int(dur * SR)
    t = np.arange(n) / SR
    f = 42 + 88 * np.exp(-t * 22)
    sub = np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-t * 6.0)
    air = bp(rng.standard_normal(n), 1000, 4200) * np.exp(-t * 32) * 0.32
    save_wav(SFX_DIR / "impact.wav", reverb(stereo(sub * 0.72 + air, 0.0), 0.16))

    print("  sfx whoosh, shutter, tick, shimmer, impact")


if __name__ == "__main__":
    print("Generating Twin launch audio...")
    build_vo()
    build_music(AUDIO / "launch-music.wav", 62.0, bpm=116.0, energetic=True)
    build_music(AUDIO / "walk-music.wav", 165.0, bpm=100.0, energetic=False)
    build_sfx()
    print("Done.")
