# /// script
# requires-python = ">=3.11"
# dependencies = [
#   "kokoro-onnx>=0.4.9",
#   "numpy>=2.0",
#   "scipy>=1.14",
#   "soundfile>=0.13",
# ]
# ///
"""Generate Twin voiceover, sleek 124 BPM modern garage/tech-house music, and bespoke tactile SFX."""

from __future__ import annotations

import json
import re
import urllib.request
from pathlib import Path

import numpy as np
import soundfile as sf
from kokoro_onnx import Kokoro
from scipy import signal

ROOT = Path(__file__).resolve().parent
AUDIO = ROOT / "public" / "audio"
VO_DIR = AUDIO / "vo"
SFX_DIR = AUDIO / "sfx"
CACHE = Path.home() / ".cache" / "kokoro"
MODEL = CACHE / "kokoro-v1.0.onnx"
VOICES = CACHE / "voices-v1.0.bin"
RELEASE = "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0"

SR = 48_000
VOICE_BLEND = (("af_heart", 0.78), ("af_sarah", 0.22))
LANG = "en-us"
SPEED = 1.15

SAY = [
    (r"\bmacOS\b", "mac O S"),
    (r"\biOS\b", "eye O S"),
    (r"\bmDNS\b", "M D N S"),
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
            urllib.request.urlretrieve(f"{RELEASE}/{name}", path)


def secs(s: float) -> int:
    return int(round(s * SR))


def tt(n: int) -> np.ndarray:
    return np.arange(n) / SR


def mtof(m: float) -> float:
    return 440.0 * (2.0 ** ((m - 69.0) / 12.0))


def stereo(x: np.ndarray, pan: float = 0.0) -> np.ndarray:
    if x.ndim == 2:
        return x
    a = (pan + 1.0) * np.pi / 4.0
    return np.stack([x * np.cos(a), x * np.sin(a)], axis=1) * np.sqrt(2.0)


def put(buf: np.ndarray, x: np.ndarray, at: float, gain: float = 1.0) -> None:
    if at < 0:
        return
    x = stereo(x) * gain
    i = secs(at)
    if i >= len(buf):
        return
    n = min(len(x), len(buf) - i)
    buf[i : i + n] += x[:n]


def filt(x: np.ndarray, kind: str, fc, order: int = 2) -> np.ndarray:
    return signal.sosfilt(signal.butter(order, fc, kind, fs=SR, output="sos"), x, axis=0)


def noise(n: int, seed: int = 0) -> np.ndarray:
    return np.random.default_rng(seed).standard_normal(n)


def sine(f, n: int, phase: float = 0.0) -> np.ndarray:
    return np.sin(2.0 * np.pi * (np.cumsum(np.broadcast_to(np.asarray(f, float), (n,)) / SR) + phase))


def tri(f, n: int) -> np.ndarray:
    ph = (np.cumsum(np.broadcast_to(np.asarray(f, float), (n,)) / SR)) % 1.0
    return 4.0 * np.abs(ph - 0.5) - 1.0


def env(n: int, a: float, r: float) -> np.ndarray:
    e = np.ones(n)
    na, nr = min(secs(a), n), min(secs(r), n)
    if na:
        e[:na] = np.linspace(0.0, 1.0, na)
    if nr:
        e[n - nr :] *= np.linspace(1.0, 0.0, nr) ** 1.8
    return e


def reverb(x: np.ndarray, decay: float = 1.8, mix: float = 0.24, tone: float = 5400, seed: int = 19) -> np.ndarray:
    n = secs(decay * 1.2)
    t = tt(n)
    ir = np.random.default_rng(seed).standard_normal((n, 2)) * np.exp(-t * 6.9 / decay)[:, None]
    ir = filt(ir, "low", tone)
    ir[: secs(0.015)] *= np.linspace(0, 1, secs(0.015))[:, None]
    ir /= np.sqrt((ir**2).sum(0)) + 1e-9
    x = stereo(x)
    wet = np.stack([signal.fftconvolve(x[:, k], ir[:, k])[: len(x)] for k in range(2)], axis=1)
    return x * (1.0 - mix) + wet * mix * 0.72


def delay(x: np.ndarray, time_s: float, fb: float = 0.30, repeats: int = 5) -> np.ndarray:
    x = stereo(x)
    y = x.copy()
    d = secs(time_s)
    for k in range(1, repeats + 1):
        if d * k >= len(x):
            break
        tap = x[: len(x) - d * k] * (fb**k)
        y[d * k :] += tap[:, ::-1] if k % 2 else tap
    return y


def master(x: np.ndarray) -> np.ndarray:
    x = filt(x, "high", 30)
    pk = float(np.abs(x).max())
    if pk > 1e-6:
        x = np.tanh(x / pk * 1.32) / np.tanh(1.32)
    return x * 0.90


def save_wav(path: Path, data: np.ndarray, sr: int = SR) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    peak = float(np.max(np.abs(data)))
    if peak > 0.96:
        data = data * (0.96 / peak)
    sf.write(path, data.astype(np.float32), sr, subtype="PCM_16")


# Fresh Organic Instruments (Warm Rhodes, Deep Sub Moog, Crisp Rim/Snap, Marimba) ---


def rhodes_chord(notes: list[int], dur: float, bright: float = 2800, gain: float = 1.0) -> np.ndarray:
    """Warm glassy FM electric piano chord with subtle stereo detune and lush decay."""
    n = secs(dur)
    t = tt(n)
    out = np.zeros((n, 2))
    for i, m in enumerate(notes):
        f = mtof(m)
        pan = -0.45 + 0.90 * (i / max(1, len(notes) - 1))
        for cents, w in ((-4.0, 0.52), (4.0, 0.48)):
            fc = f * (2.0 ** (cents / 1200.0))
            tine = 1.65 * np.exp(-t * 8.5) * np.sin(2.0 * np.pi * fc * 2.0 * t)
            body = np.sin(2.0 * np.pi * fc * t + tine) * np.exp(-t * 1.55)
            bell = np.sin(2.0 * np.pi * fc * 4.0 * t) * np.exp(-t * 16.0) * 0.14
            out += stereo((body + bell) * w, pan * (0.85 if cents < 0 else 1.0))
    out = filt(out, "low", bright) / max(1, len(notes))
    return out * env(n, 0.006, min(0.28, dur * 0.35))[:, None] * gain


def marimba(m: int, dur: float = 0.38, gain: float = 1.0) -> np.ndarray:
    """Crisp organic wooden marimba / kalimba pluck — warm, tactile, non-cheesy."""
    n = secs(dur)
    t = tt(n)
    f = mtof(m)
    fund = np.sin(2.0 * np.pi * f * t) * np.exp(-t * 8.5)
    over = np.sin(2.0 * np.pi * f * 3.98 * t) * np.exp(-t * 36.0) * 0.24
    mallet = filt(noise(n, m), "band", [1800, 5200]) * np.exp(-t * 160.0) * 0.18
    return (fund + over + mallet) * env(n, 0.002, 0.03) * gain


def sub_bass(m: int, dur: float, glide_from: int | None = None, gain: float = 1.0) -> np.ndarray:
    """Warm, punchy modern sub-triangle bass with optional pitch glide."""
    n = secs(dur)
    t = tt(n)
    f1 = mtof(m)
    if glide_from is not None:
        f0 = mtof(glide_from)
        f = f1 + (f0 - f1) * np.exp(-t * 28.0)
    else:
        f = f1
    sig = sine(f, n) * 0.72 + filt(tri(f, n), "low", 340) * 0.38
    return np.tanh(sig * 1.25) * (0.62 + 0.38 * np.exp(-t * 7.5)) * env(n, 0.006, 0.045) * gain


def tight_kick(gain: float = 1.0) -> np.ndarray:
    """Clean, tight modern house/garage kick with warm sub punch."""
    n = secs(0.32)
    t = tt(n)
    f = 48.0 + 135.0 * np.exp(-t * 38.0)
    sub = sine(f, n) * np.exp(-t * 10.5)
    knock = filt(noise(n, 71), "band", [1200, 4200]) * np.exp(-t * 220.0) * 0.28
    return np.tanh((sub * 1.15 + knock) * 1.45) * gain


def rim_snap(gain: float = 1.0, seed: int = 81) -> np.ndarray:
    """Organic crisp rimshot + finger snap groove (replaces harsh generic claps)."""
    n = secs(0.18)
    t = tt(n)
    wood = np.sin(2.0 * np.pi * (440.0 + 380.0 * np.exp(-t * 110.0)) * t) * np.exp(-t * 58.0) * 0.55
    snap_l = filt(noise(n, seed), "band", [1600, 5600]) * np.exp(-t * 48.0) * 0.52
    snap_r = np.roll(filt(noise(n, seed + 1), "band", [1800, 6200]) * np.exp(-t * 44.0) * 0.52, secs(0.009))
    snap_r[: secs(0.009)] = 0.0
    out = np.stack([wood + snap_l, wood + snap_r], axis=1)
    return out * gain


def shaker(gain: float = 1.0, open_: bool = False, seed: int = 91) -> np.ndarray:
    """Silky, airy 16th-note shaker/hat texture."""
    n = secs(0.24 if open_ else 0.065)
    t = tt(n)
    nz = filt(noise(n, seed), "band", [6200, 13500])
    e = np.minimum(t / (0.012 if open_ else 0.006), 1.0) * np.exp(-t * (14.0 if open_ else 68.0))
    return nz * e * 0.34 * gain


# Voiceover (unchanged crisp 1.15x blend) -------------------------------------


def load_voice_vector() -> np.ndarray:
    bank = np.load(VOICES)
    vec = sum(weight * bank[name] for name, weight in VOICE_BLEND)
    return vec.astype(np.float32)


def synth_phrase(kokoro: Kokoro, voice_vec: np.ndarray, text: str) -> tuple[np.ndarray, int]:
    tokens = re.split(r"\s*(\|\||\|)\s*", text.strip())
    chunks: list[np.ndarray] = []
    for tok in tokens:
        if not tok:
            continue
        if tok == "||":
            chunks.append(np.zeros(int(0.13 * SR), dtype=np.float32))
            continue
        if tok == "|":
            chunks.append(np.zeros(int(0.08 * SR), dtype=np.float32))
            continue
        say = spoken(tok)
        part_speed = SPEED * 0.96 if len(say.split()) <= 2 else SPEED
        samples, src_sr = kokoro.create(say, voice=voice_vec, speed=part_speed, lang=LANG)
        nz = np.flatnonzero(np.abs(samples) > 0.008)
        if len(nz):
            samples = samples[max(0, nz[0] - int(0.025 * src_sr)) : min(len(samples), nz[-1] + int(0.065 * src_sr))]
        up = signal.resample_poly(samples, SR, src_sr).astype(np.float32)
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
        samples = filt(samples, "high", 70.0, 2).astype(np.float32)
        peak = float(np.max(np.abs(samples)))
        if peak > 1e-6:
            samples = samples * (0.92 / peak)
        out = VO_DIR / f"{key}.wav"
        save_wav(out, samples, sr)
        dur = len(samples) / sr
        clean_text = re.sub(r"\s*\|\|?\s*", " ", text).strip()
        meta[key] = {"duration": round(dur, 3), "text": clean_text}
        print(f"  vo  {key:18s}  {dur:5.2f}s")
    (ROOT / "src" / "vo.json").write_text(json.dumps(meta, indent=2) + "\n")
    return meta


# Bespoke Twin Attention SFX (Completely Distinct from Pubkeychain!) ----------


def sfx_ping(midi_note: int, pan: float = 0.0) -> np.ndarray:
    """Tactile attention ping for rapid screenshot flashes: glass-marimba chime + crisp sub-thump."""
    n = secs(0.55)
    t = tt(n)
    f = mtof(midi_note)
    # Tight tactile sub pop
    thump = sine(54.0 + 130.0 * np.exp(-t * 45.0), n) * np.exp(-t * 15.0) * 0.55
    # Bright glassy harmonic bell + organic mallet transient
    bell = (
        np.sin(2.0 * np.pi * f * t) * np.exp(-t * 7.2) * 0.52
        + np.sin(2.0 * np.pi * f * 2.0 * t) * np.exp(-t * 14.0) * 0.28
        + np.sin(2.0 * np.pi * f * 3.0 * t) * np.exp(-t * 24.0) * 0.14
    )
    click = filt(noise(n, midi_note), "band", [2600, 7400]) * np.exp(-t * 180.0) * 0.28
    out = stereo(thump, 0.0) + stereo(bell + click, pan)
    return reverb(out, decay=0.9, mix=0.22, tone=6800)


def sfx_reveal() -> np.ndarray:
    """Twin's signature dual-device lock-in reveal: warm sub bloom + crisp two-interval crystalline chord."""
    n = secs(2.4)
    t = tt(n)
    out = np.zeros((n, 2))
    # Tight deep sub pulse (no noisy crash cymbal!)
    sub = sine(44.0 + 68.0 * np.exp(-t * 14.0), n) * np.exp(-t * 2.8) * 0.72
    put(out, stereo(sub, 0.0), 0.0)
    # Two-device sync chord: Android (left) + iPhone (right) locking into Dmaj9
    left_notes = [62, 69, 73]   # D4, A4, C#5
    right_notes = [66, 74, 78]  # F#4, D5, F#5
    for i, m in enumerate(left_notes):
        put(out, stereo(marimba(m, 1.3, 0.34), pan=-0.55), i * 0.028)
    for i, m in enumerate(right_notes):
        put(out, stereo(marimba(m, 1.3, 0.34), pan=0.55), 0.045 + i * 0.028)
    # Airy harmonic halo
    put(out, rhodes_chord([62, 66, 69, 73, 76], 2.0, bright=4600, gain=0.55), 0.0)
    return reverb(out, decay=2.1, mix=0.34, tone=7200)


def _kalimba_note(m: int, dur: float = 0.30, gain: float = 1.0) -> np.ndarray:
    """Bright, crisp glassy-wooden kalimba pluck for lively playful UI transitions."""
    n = secs(dur)
    t = tt(n)
    f = mtof(m)
    fund = np.sin(2.0 * np.pi * f * t) * np.exp(-t * 10.5)
    o2 = np.sin(2.0 * np.pi * f * 2.0 * t) * np.exp(-t * 22.0) * 0.28
    o3 = np.sin(2.0 * np.pi * f * 3.98 * t) * np.exp(-t * 42.0) * 0.16
    tk = filt(noise(n, m), "band", [2200, 6500]) * np.exp(-t * 180.0) * 0.22
    return (fund + o2 + o3 + tk) * env(n, 0.0015, 0.025) * gain


def _bpop(f0: float, f1: float, dur: float = 0.06, gain: float = 1.0) -> np.ndarray:
    """Playful tactile upward pitch-pop accent (zero noisy whoosh)."""
    n = secs(dur)
    t = tt(n)
    u = t / t[-1]
    f = f0 + (f1 - f0) * (u**0.75)
    return sine(f, n) * (np.sin(np.pi * u) ** 0.9) * np.exp(-t * 18.0) * gain


def sfx_slide() -> np.ndarray:
    """Playful tactile bubble-pop into a bright ascending kalimba flick (F#5 -> A5)."""
    y = np.zeros((secs(0.55), 2))
    put(y, stereo(_bpop(310.0, 640.0, 0.055, 0.65), pan=-0.35), 0.0)
    put(y, stereo(_kalimba_note(78, 0.26, 0.52), pan=-0.25), 0.045)  # F#5
    put(y, stereo(_kalimba_note(81, 0.36, 0.72), pan=0.35), 0.105)   # A5
    return reverb(y, decay=0.75, mix=0.18, tone=7200)


def sfx_slide2() -> np.ndarray:
    """Alive crisp organic finger-snap + bouncy syncopated two-tone sparkle (E5 -> A5 + D6)."""
    y = np.zeros((secs(0.55), 2))
    n = secs(0.09)
    t = tt(n)
    wood = np.sin(2.0 * np.pi * (520.0 + 480.0 * np.exp(-t * 120.0)) * t) * np.exp(-t * 75.0) * 0.55
    crisp = filt(noise(n, 77), "band", [1800, 6200]) * np.exp(-t * 65.0) * 0.60
    put(y, stereo((wood + crisp) * 0.55, pan=-0.30), 0.0)
    put(y, stereo(_kalimba_note(76, 0.24, 0.56), pan=-0.15), 0.032)  # E5
    put(y, stereo(_kalimba_note(81, 0.34, 0.74), pan=0.30), 0.095)   # A5
    put(y, stereo(_kalimba_note(86, 0.28, 0.26), pan=0.45), 0.102)   # D6 glint
    return reverb(y, decay=0.80, mix=0.22, tone=7200)


def sfx_tap() -> np.ndarray:
    """Crisp tactile macOS glass / phone haptic tap."""
    n = secs(0.09)
    t = tt(n)
    pop = sine(780.0 + 620.0 * np.exp(-t * 140.0), n) * np.exp(-t * 72.0) * 0.55
    tick = filt(noise(n, 111), "band", [3200, 8200]) * np.exp(-t * 240.0) * 0.32
    return stereo(pop + tick, 0.0)


def sfx_shutter() -> np.ndarray:
    """Dual-curtain crisp mechanical camera shutter click."""
    n = secs(0.20)
    t = tt(n)
    c1 = filt(noise(n, 121), "band", [2600, 9400]) * np.exp(-t * 120.0) * 0.68
    c2 = np.roll(filt(noise(n, 122), "band", [2200, 7800]) * np.exp(-t * 105.0) * 0.55, secs(0.036))
    c2[: secs(0.036)] = 0.0
    body = sine(220.0 + 160.0 * np.exp(-t * 90.0), n) * np.exp(-t * 55.0) * 0.34
    return reverb(stereo(c1 + c2 + body, 0.0), decay=0.35, mix=0.14)


def sfx_chime() -> np.ndarray:
    """Bright two-note ascending crystalline sync bell (Twin outro/intro signature)."""
    y = np.zeros((secs(1.9), 2))
    put(y, stereo(marimba(74, 1.2, 0.55), -0.35), 0.0)   # D5
    put(y, stereo(marimba(81, 1.4, 0.62), 0.35), 0.11)   # A5
    put(y, stereo(marimba(86, 1.5, 0.42), 0.0), 0.22)    # D6
    return reverb(delay(y, 0.14, 0.25, 4), decay=1.8, mix=0.35, tone=7600)


def build_sfx() -> None:
    SFX_DIR.mkdir(parents=True, exist_ok=True)
    # 4 ascending harmonic attention pings (A4 -> B4 -> D5 -> F#5) for the rapid screenshot montage!
    items = [
        ("ping1", lambda: sfx_ping(69, pan=-0.35)),
        ("ping2", lambda: sfx_ping(71, pan=0.35)),
        ("ping3", lambda: sfx_ping(74, pan=-0.25)),
        ("ping4", lambda: sfx_ping(78, pan=0.25)),
        ("reveal", sfx_reveal),
        ("slide", sfx_slide),
        ("slide2", sfx_slide2),
        ("tap", sfx_tap),
        ("shutter", sfx_shutter),
        ("chime", sfx_chime),
    ]
    for name, fn in items:
        y = stereo(fn())
        pk = float(np.abs(y).max())
        if pk > 1e-6:
            y = y * (0.90 / pk)
        save_wav(SFX_DIR / f"{name}.wav", y)
    print("  sfx ping1..4, reveal, slide, slide2, tap, shutter, chime")


# Fresh 124 BPM Sleek Future-Garage / Modern Tech-House Groove ----------------


def build_launch_music(total_sec: float, drop_sec: float, outro_sec: float) -> np.ndarray:
    """Modern 124 BPM warm Rhodes + sub bass + rim/snap + marimba groove in D major9 / B minor9."""
    beat = 60.0 / 124.0
    bar = beat * 4.0
    swing = beat * 0.055
    n = secs(total_sec + 3.0)

    keys = np.zeros((n, 2))
    mel = np.zeros((n, 2))
    drums = np.zeros((n, 2))
    low = np.zeros((n, 2))

    # Uplifting, modern tech-product harmony: Bm9 -> Gmaj9 -> Dmaj9 -> A6/9
    chords = [
        (35, [59, 62, 66, 69, 73]),  # Bm9
        (31, [55, 59, 62, 66, 69]),  # Gmaj9
        (38, [57, 62, 66, 69, 73]),  # Dmaj9
        (33, [57, 61, 64, 66, 71]),  # A6/9
    ]
    hooks = [
        [(0.0, 74), (0.75, 73), (1.5, 69), (2.75, 71), (3.5, 74)],
        [(0.0, 71), (0.75, 69), (1.5, 66), (2.5, 69), (3.5, 71)],
        [(0.0, 78), (0.75, 76), (1.5, 74), (2.75, 73), (3.5, 74)],
        [(0.0, 73), (0.75, 71), (1.5, 69), (2.5, 66), (3.5, 69)],
    ]

    # Section 1: Opening Hook (warm stripped-back pulse + gentle keys; pulls back cleanly during Tease pings!)
    tease_start = max(0.0, drop_sec - 2.35)
    t = 0.0
    b_idx = 0
    while t < tease_start:
        root, notes = chords[b_idx % len(chords)]
        put(keys, rhodes_chord(notes, min(bar, tease_start - t) * 0.96, bright=2200, gain=0.58), t)
        put(low, sub_bass(root, min(bar * 0.85, tease_start - t), gain=0.46), t)
        for i in range(8):
            at = t + i * (beat * 0.5) + (swing if i % 2 else 0.0)
            if at >= tease_start - 0.15:
                break
            put(drums, stereo(shaker(0.55 if i % 2 else 0.30, seed=10 + i), pan=-0.25 if i % 2 else 0.25), at)
        for e in (0.0, 2.5):
            if t + e * beat < tease_start - 0.15:
                put(drums, tight_kick(0.58), t + e * beat)
        t += bar
        b_idx += 1

    # Section 2: Brief breathless tension bed during Tease screenshot flashes (lets ping1..4 shine!)
    put(keys, rhodes_chord(chords[3][1], max(0.5, drop_sec - tease_start - 0.08), bright=1600, gain=0.32), tease_start)

    # Section 3: Main Groove from Brand drop through CLI (sleek 2-step / future-garage bounce)
    bars = max(1, int(np.ceil((outro_sec - drop_sec) / bar)))
    for b in range(bars):
        s = drop_sec + b * bar
        if s >= outro_sec:
            break
        root, notes = chords[b % len(chords)]
        motif = hooks[b % len(hooks)]

        # Syncopated glassy Rhodes chord stabs (groovy, airy, never wall-of-sound)
        for stab_beat, stab_dur, stab_g in ((0.0, beat * 1.4, 0.72), (1.5, beat * 1.1, 0.56), (2.75, beat * 1.0, 0.62)):
            at = s + stab_beat * beat
            if at < outro_sec:
                put(keys, rhodes_chord(notes, stab_dur, bright=3200, gain=stab_g), at)

        # Bouncy melodic sub bassline with octave pop & glide
        bass_pat = [
            (0.0, root, None, beat * 0.85, 0.72),
            (1.5, root, None, beat * 0.65, 0.64),
            (2.25, root + 7, root, beat * 0.55, 0.56),
            (3.0, root + 12, root + 7, beat * 0.55, 0.58),
            (3.5, root + 7, None, beat * 0.42, 0.50),
        ]
        for b_off, note, gl, dur, g in bass_pat:
            at = s + b_off * beat
            if at < outro_sec:
                put(low, sub_bass(note, dur, glide_from=gl, gain=g), at)

        # Tasteful marimba/kalimba top hook (groovy, crisp, spaced out)
        for idx, (m_off, m_note) in enumerate(motif):
            at = s + m_off * beat + (swing if int(m_off * 4) % 2 else 0.0)
            if at < outro_sec:
                put(mel, stereo(marimba(m_note, 0.36, 0.34), pan=-0.38 if idx % 2 == 0 else 0.38), at)

        # Modern 2-step / garage drums: tight kick + organic rim/snap + swung crisp shakers
        for k_off, kg in ((0.0, 0.92), (1.75, 0.76), (2.5, 0.88)):
            at = s + k_off * beat
            if at < outro_sec:
                put(drums, tight_kick(kg), at)
        for r_off in (1.0, 3.0):
            at = s + r_off * beat
            if at < outro_sec:
                put(drums, rim_snap(0.76, seed=80 + b), at)
        for i in range(16):
            at = s + i * (beat * 0.25) + (swing * 0.5 if i % 2 else 0.0)
            if at >= outro_sec:
                break
            g = 0.78 if i % 4 == 2 else (0.36 if i % 2 == 1 else 0.48)
            put(drums, stereo(shaker(g, open_=(i == 14), seed=20 + i), pan=0.28 if i % 2 else -0.28), at)

    # Section 4: Warm crystalline Outro chord (Dmaj9) + soft tail
    put(keys, rhodes_chord([50, 57, 62, 66, 69, 73, 76], 4.2, bright=3800, gain=0.88), outro_sec)
    put(low, sub_bass(38, 3.2, gain=0.68), outro_sec)
    put(drums, tight_kick(0.78), outro_sec)
    for i, m in enumerate([74, 78, 81, 86]):
        put(mel, stereo(marimba(m, 0.8, 0.32), pan=-0.45 + 0.3 * i), outro_sec + 0.12 + i * 0.22)

    # Subtle sidechain glue on keys from main kick beats so the mix breathes cleanly!
    sc = np.ones(n, dtype=np.float64)
    for b in range(bars):
        s = drop_sec + b * bar
        for k_off in (0.0, 1.75, 2.5):
            i0 = secs(s + k_off * beat)
            dl = secs(0.16)
            if i0 + dl < n:
                sc[i0 : i0 + dl] *= 0.62 + 0.38 * (np.linspace(0.0, 1.0, dl) ** 0.7)
    keys *= sc[:, None]

    mix = reverb(keys, 1.9, 0.28) + reverb(delay(mel, beat * 0.75, 0.28, 4), 1.7, 0.30) + reverb(drums, 0.75, 0.07) + low
    mix = mix[: secs(total_sec)]
    mix *= env(len(mix), 0.18, 1.6)[:, None]
    return master(mix)


def build_walk_music(total_sec: float = 165.0) -> np.ndarray:
    """Chill, warm 102 BPM Rhodes + soft marimba + gentle rim/shaker lounge groove for the Walkthrough."""
    beat = 60.0 / 102.0
    bar = beat * 4.0
    swing = beat * 0.06
    n = secs(total_sec + 3.0)
    keys = np.zeros((n, 2))
    mel = np.zeros((n, 2))
    drums = np.zeros((n, 2))
    low = np.zeros((n, 2))

    chords = [
        (35, [59, 62, 66, 69, 73]),
        (31, [55, 59, 62, 66, 69]),
        (38, [57, 62, 66, 69, 73]),
        (33, [57, 61, 64, 66, 71]),
    ]
    for b in range(int(total_sec / bar) + 1):
        s = b * bar
        root, notes = chords[b % len(chords)]
        put(keys, rhodes_chord(notes, bar * 0.94, bright=2100, gain=0.62), s)
        put(low, sub_bass(root, bar * 0.84, gain=0.46), s)
        if b % 2 == 0:
            put(mel, stereo(marimba(notes[-1] + 12, 0.45, 0.18), -0.35), s + beat * 1.5)
            put(mel, stereo(marimba(notes[-2] + 12, 0.45, 0.16), 0.35), s + beat * 3.0)
        if b >= 1:
            put(drums, tight_kick(0.56), s)
            put(drums, tight_kick(0.42), s + beat * 2.5)
            put(drums, rim_snap(0.42, seed=40 + b), s + beat * 1.0)
            put(drums, rim_snap(0.46, seed=50 + b), s + beat * 3.0)
            for i in range(8):
                put(drums, stereo(shaker(0.36 if i % 2 else 0.22, seed=60 + i), pan=0.22 if i % 2 else -0.22), s + i * beat * 0.5 + (swing if i % 2 else 0.0))

    mix = reverb(keys, 2.2, 0.30) + reverb(delay(mel, beat * 0.75, 0.26, 4), 2.0, 0.32) + reverb(drums, 0.85, 0.08) + low
    mix = mix[: secs(total_sec)]
    mix *= env(len(mix), 0.7, 2.2)[:, None]
    return master(mix)


if __name__ == "__main__":
    print("Generating fresh Twin music, bespoke SFX, and lively voiceover...")
    build_vo()
    tm = json.loads((ROOT / "src" / "timing.json").read_text())
    fps, L = tm["fps"], tm["launch"]
    drop_s = (L["hook"] + L["tease"]) / fps
    outro_s = (L["hook"] + L["tease"] + L["brand"] + L["menubar"] + L["pair"] + L["capture"] + L["cli"]) / fps
    total_s = outro_s + L["outro"] / fps
    save_wav(AUDIO / "launch-music.wav", build_launch_music(total_s + 1.0, drop_sec=drop_s, outro_sec=outro_s))
    print(f"  mus launch-music.wav  {total_s:.1f}s @ 124 bpm (drop @ {drop_s:.2f}s, outro @ {outro_s:.2f}s)")
    save_wav(AUDIO / "walk-music.wav", build_walk_music(165.0))
    print("  mus walk-music.wav   165.0s @ 102 bpm")
    build_sfx()
    print("Done.")
