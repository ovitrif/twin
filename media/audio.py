# /// script
# requires-python = ">=3.11"
# dependencies = [
#   "kokoro-onnx>=0.4.9",
#   "numpy>=2.0",
#   "scipy>=1.14",
#   "soundfile>=0.13",
# ]
# ///
"""Generate lively voiceover (Kokoro ONNX), energetic music, and punchy SFX for Twin launch media."""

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
# Bright, energetic female blend leaning on af_heart at brisk launch pacing.
VOICE_BLEND = (("af_heart", 0.78), ("af_sarah", 0.22))
LANG = "en-us"
SPEED = 1.15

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
    x = stereo(x) * gain
    i = secs(at)
    if i >= len(buf):
        return
    n = min(len(x), len(buf) - i)
    buf[i : i + n] += x[:n]


def filt(x: np.ndarray, kind: str, fc, order: int = 2) -> np.ndarray:
    return signal.sosfilt(signal.butter(order, fc, kind, fs=SR, output="sos"), x, axis=0)


def sweep(x: np.ndarray, kind: str, fcs: np.ndarray, block: int = 256) -> np.ndarray:
    y = np.zeros_like(x)
    zi = None
    for s in range(0, len(x), block):
        sos = signal.butter(2, float(np.clip(fcs[s], 30, SR / 2.2)), kind, fs=SR, output="sos")
        if zi is None:
            zi = np.zeros((sos.shape[0], 2) + x.shape[1:])
        y[s : s + block], zi = signal.sosfilt(sos, x[s : s + block], axis=0, zi=zi)
    return y


def noise(n: int, seed: int = 0) -> np.ndarray:
    return np.random.default_rng(seed).standard_normal(n)


def saw(f, n: int, phase: float = 0.0) -> np.ndarray:
    ph = np.cumsum(np.broadcast_to(np.asarray(f, float), (n,)) / SR) + phase
    return 2.0 * (ph % 1.0) - 1.0


def sine(f, n: int) -> np.ndarray:
    return np.sin(2.0 * np.pi * np.cumsum(np.broadcast_to(np.asarray(f, float), (n,)) / SR))


def env(n: int, a: float, r: float) -> np.ndarray:
    e = np.ones(n)
    na, nr = min(secs(a), n), min(secs(r), n)
    if na:
        e[:na] = np.linspace(0, 1, na)
    if nr:
        e[n - nr :] *= np.linspace(1, 0, nr) ** 2
    return e


def reverb(x: np.ndarray, decay: float = 2.2, mix: float = 0.28, tone: float = 6000, seed: int = 1) -> np.ndarray:
    n = secs(decay * 1.25)
    t = tt(n)
    ir = np.random.default_rng(seed).standard_normal((n, 2)) * np.exp(-t * 6.9 / decay)[:, None]
    ir = filt(ir, "low", tone)
    ir[: secs(0.012)] *= np.linspace(0, 1, secs(0.012))[:, None]
    ir /= np.sqrt((ir**2).sum(0))
    x = stereo(x)
    wet = np.stack([signal.fftconvolve(x[:, k], ir[:, k])[: len(x)] for k in range(2)], axis=1)
    return x * (1.0 - mix) + wet * mix * 0.72


def delay(x: np.ndarray, time_s: float, fb: float = 0.35, repeats: int = 6) -> np.ndarray:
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
    x = filt(x, "high", 28)
    pk = float(np.abs(x).max())
    if pk > 1e-6:
        x = np.tanh(x / pk * 1.38) / np.tanh(1.38)
    return x * 0.90


def save_wav(path: Path, data: np.ndarray, sr: int = SR) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    peak = float(np.max(np.abs(data)))
    if peak > 0.96:
        data = data * (0.96 / peak)
    sf.write(path, data.astype(np.float32), sr, subtype="PCM_16")


# Instruments -----------------------------------------------------------------


def kick(gain: float = 1.0, tone: float = 1.0) -> np.ndarray:
    n = secs(0.45)
    t = tt(n)
    f = 46 + 122 * tone * np.exp(-t * 30)
    body = sine(f, n) * np.exp(-t * 7.2)
    click = filt(noise(n, 3), "high", 2600) * np.exp(-t * 380) * 0.26
    return np.tanh((body + click) * 1.55) * gain


def clap(gain: float = 1.0) -> np.ndarray:
    n = secs(0.35)
    t = tt(n)
    nz = filt(noise(n, 5), "band", [950, 7400])
    e = np.exp(-t * 17)
    for off in (0.0, 0.010, 0.020):
        i = secs(off)
        e[i : i + secs(0.008)] += 0.82
    body = sine(192, n) * np.exp(-t * 32) * 0.35
    return (nz * e * 0.52 + body) * gain


def hat(gain: float = 1.0, open_: bool = False, seed: int = 9) -> np.ndarray:
    n = secs(0.42 if open_ else 0.08)
    t = tt(n)
    return filt(noise(n, seed), "high", 7600) * np.exp(-t * (10 if open_ else 58)) * 0.36 * gain


def crash(gain: float = 1.0) -> np.ndarray:
    n = secs(2.2)
    t = tt(n)
    return stereo(filt(noise(n, 11), "high", 3600) * np.exp(-t * 2.3) * 0.30 * gain)


def pad(notes: list[int], dur: float, cutoff: float = 1750, a: float = 0.25, r: float = 0.7, gain: float = 1.0) -> np.ndarray:
    n = secs(dur + r)
    out = np.zeros((n, 2))
    for i, m in enumerate(notes):
        for k, cents in enumerate((-8, 0, 8)):
            v = saw(mtof(m) * (2.0 ** (cents / 1200.0)), n, phase=(i * 0.31 + k * 0.17) % 1.0)
            out += stereo(v, pan=(k - 1) * 0.65)
    out = filt(out, "low", cutoff) / (len(notes) * 3)
    return out * env(n, a, r)[:, None] * gain


def pluck(m: int, dur: float = 0.42, bright: float = 3600, gain: float = 1.0) -> np.ndarray:
    n = secs(dur)
    t = tt(n)
    f = mtof(m)
    v = saw(f, n) * 0.6 + np.sign(saw(f * 1.0015, n)) * 0.24
    hi = filt(v, "low", bright) * np.exp(-t * 14)
    lo = filt(v, "low", bright / 3.8) * np.exp(-t * 5)
    return (hi + lo * 0.6) * env(n, 0.002, 0.04) * gain


def bass(m: int, dur: float, gain: float = 1.0) -> np.ndarray:
    n = secs(dur)
    t = tt(n)
    f = mtof(m)
    v = sine(f, n) + 0.36 * filt(saw(f, n), "low", 560)
    return np.tanh(v * 1.32) * (0.56 + 0.44 * np.exp(-t * 6.5)) * env(n, 0.004, 0.05) * gain


# Voiceover -------------------------------------------------------------------


def load_voice_vector() -> np.ndarray:
    bank = np.load(VOICES)
    vec = sum(weight * bank[name] for name, weight in VOICE_BLEND)
    return vec.astype(np.float32)


def synth_phrase(kokoro: Kokoro, voice_vec: np.ndarray, text: str) -> tuple[np.ndarray, int]:
    """Synthesize cleanly at 48 kHz with brisk, natural brand pauses (`||` = 130ms, `|` = 80ms)."""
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


# Punchy Pubkeychain-grade Sound Effects --------------------------------------


def sfx_whoosh() -> np.ndarray:
    n = secs(0.75)
    t = tt(n)
    u = t / t[-1]
    shape = np.sin(np.pi * u**0.7) ** 2
    nz = np.stack([noise(n, 21), noise(n, 22)], axis=1)
    fc = 380 + 4200 * np.sin(np.pi * u) ** 1.4
    y = sweep(nz, "low", fc) * shape[:, None]
    pan = np.stack([1.0 - u * 0.8, 0.2 + u * 0.8], axis=1)
    return reverb(y * pan * 0.65, decay=1.0, mix=0.24)


def sfx_impact() -> np.ndarray:
    n = secs(2.6)
    t = tt(n)
    boom = sine(40 + 76 * np.exp(-t * 10), n) * np.exp(-t * 1.8)
    snap = filt(noise(n, 31), "low", 2800) * np.exp(-t * 7.5) * 0.52
    y = stereo(np.tanh((boom * 1.2 + snap) * 1.45) * 0.82)
    put(y, crash(0.72), 0.0)
    return reverb(y, decay=2.4, mix=0.32)


def sfx_hit() -> np.ndarray:
    n = secs(0.75)
    t = tt(n)
    body = sine(64 + 165 * np.exp(-t * 36), n) * np.exp(-t * 9.5)
    snap = filt(noise(n, 41), "band", [1200, 8200]) * np.exp(-t * 30) * 0.62
    return reverb(np.tanh((body + snap) * 1.5) * 0.72, decay=1.2, mix=0.28)


def sfx_shutter() -> np.ndarray:
    n = secs(0.22)
    t = tt(n)
    c1 = sine(2500, n) * np.exp(-t * 125) * 0.50
    c2 = filt(noise(n, 47), "band", [2400, 9200]) * np.exp(-t * 72) * 0.72
    body = sine(180 + 180 * np.exp(-t * 60), n) * np.exp(-t * 42) * 0.38
    return reverb(stereo(c1 + c2 + body, 0.0), decay=0.45, mix=0.18)


def sfx_tick() -> np.ndarray:
    n = secs(0.11)
    t = tt(n)
    return sine(2200, n) * np.exp(-t * 68) * 0.42 + filt(noise(n, 51), "high", 5200) * np.exp(-t * 280) * 0.22


def sfx_shimmer() -> np.ndarray:
    y = np.zeros((secs(2.6), 2))
    # Bright E minor9 / G major9 sparkle
    for i, m in enumerate([76, 79, 83, 86, 88, 91]):
        put(y, stereo(pluck(m, 1.0, bright=6200, gain=0.26), pan=(i % 2) * 1.2 - 0.6), i * 0.06)
    return reverb(delay(y, 0.16, 0.30), decay=2.2, mix=0.42)


def sfx_rise() -> np.ndarray:
    n = secs(1.2)
    t = tt(n)
    u = t / t[-1]
    y = sweep(np.stack([noise(n, 61), noise(n, 62)], axis=1), "low", 340 + 7200 * u**2) * (u**2)[:, None]
    tone = stereo(sine(mtof(52) * 2.0 ** (u * 2.0), n) * u**3 * 0.18)
    return y * 0.45 + tone


def build_sfx() -> None:
    SFX_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in [
        ("whoosh", sfx_whoosh),
        ("impact", sfx_impact),
        ("hit", sfx_hit),
        ("shutter", sfx_shutter),
        ("tick", sfx_tick),
        ("shimmer", sfx_shimmer),
        ("rise", sfx_rise),
    ]:
        y = stereo(fn())
        pk = float(np.abs(y).max())
        if pk > 1e-6:
            y = y * (0.90 / pk)
        save_wav(SFX_DIR / f"{name}.wav", y)
    print("  sfx whoosh, impact, hit, shutter, tick, shimmer, rise")


# Lively, High-Energy Launch & Walkthrough Music ------------------------------


def build_launch_music(total_sec: float = 54.0, drop_sec: float = 5.4) -> np.ndarray:
    """Energetic 144 BPM modern electronic underscore inspired by Pubkeychain's lively bounce."""
    beat = 60.0 / 144.0
    bar = beat * 4.0
    n = secs(total_sec + 3.0)
    pads = np.zeros((n, 2))
    arps = np.zeros((n, 2))
    drums = np.zeros((n, 2))
    low = np.zeros((n, 2))

    # Em9 -> Cmaj9 -> Gmaj9 -> Dsus2 (fresh, bright hardware launch harmony)
    chords = [
        (40, [52, 59, 62, 66, 67]),
        (36, [48, 55, 59, 62, 64]),
        (43, [55, 62, 66, 69, 71]),
        (38, [50, 57, 62, 64, 69]),
    ]

    # Hook teaser: warm building pad + crisp pulse + riser into the Brand drop
    put(pads, pad(chords[0][1], drop_sec, cutoff=1900, a=0.35, r=0.25, gain=0.65), 0.0)
    put(low, bass(40, drop_sec * 0.92, 0.50), 0.0)
    for k in np.arange(0.0, drop_sec - 0.8, beat):
        put(drums, hat(0.65, seed=13), k + beat * 0.5)
    for k in np.arange(0.0, drop_sec - 1.2, beat * 2.0):
        put(drums, kick(0.72, 0.85), k)
    if drop_sec > 1.4:
        put(pads, sfx_rise(), drop_sec - 1.25, 0.52)
    # Clap build right before Brand drop
    for i in range(4):
        put(drums, clap(0.22 + 0.14 * i), drop_sec - beat + i * beat * 0.25)

    # Main energetic groove from Brand drop through CLI
    outro_sec = total_sec - 4.8
    bars = max(1, int(np.ceil((outro_sec - drop_sec) / bar)))
    for b in range(bars):
        s = drop_sec + b * bar
        if s >= outro_sec:
            break
        root, notes = chords[b % len(chords)]
        put(pads, pad(notes, bar, cutoff=1700, a=0.04, r=0.32, gain=0.52), s)
        # Bouncy syncopated bassline
        for e in (0, 1, 3, 4, 6, 7):
            put(low, bass(root + (12 if e in (3, 7) else 0), beat * 0.45, 0.54), s + e * beat * 0.5)
        # Sparkling stereo 16th-note arpeggios
        tones = [notes[0] + 12, notes[1] + 12, notes[2] + 12, notes[3] + 12]
        for i in range(16):
            at = s + i * beat * 0.25
            if at >= outro_sec:
                break
            note = tones[[0, 1, 2, 3, 2, 1, 3, 2][i % 8]]
            put(arps, stereo(pluck(note, 0.30, bright=3800, gain=0.14), pan=0.35 * np.sin(i)), at)
        # Punchy modern drums
        for e in (0.0, 1.75, 2.5):
            put(drums, kick(0.88), s + e * beat)
        put(drums, clap(0.58), s + 2.0 * beat)
        for i in range(8):
            put(drums, hat(0.82 if i % 2 else 0.45, seed=9 + i), s + i * beat * 0.5)
        put(drums, hat(0.56, open_=True), s + 3.5 * beat)
        if b % 4 == 0:
            put(drums, crash(0.78 if b == 0 else 0.46), s)

    # Bright, confident outro chord + sparkle
    put(pads, pad([52, 59, 64, 67, 71, 76], 4.8, cutoff=2400, a=0.03, r=2.0, gain=0.82), outro_sec)
    put(low, bass(40, 3.2, 0.65), outro_sec)
    put(drums, kick(0.92), outro_sec)
    put(drums, crash(0.85), outro_sec)
    for i, m in enumerate([76, 83, 88, 86, 83, 79, 76]):
        put(arps, stereo(pluck(m, 0.9, bright=5200, gain=0.18), pan=(i % 2) - 0.5), outro_sec + 0.25 + i * beat)

    mix = reverb(pads, 2.8, 0.34) + reverb(delay(arps, beat * 0.75, 0.36), 2.4, 0.38) + reverb(drums, 1.0, 0.08) + low
    mix = mix[: secs(total_sec)]
    mix *= env(len(mix), 0.25, 1.8)[:, None]
    return master(mix)


def build_walk_music(total_sec: float = 165.0) -> np.ndarray:
    beat = 60.0 / 104.0
    bar = beat * 4.0
    n = secs(total_sec + 2.0)
    pads = np.zeros((n, 2))
    arps = np.zeros((n, 2))
    drums = np.zeros((n, 2))
    low = np.zeros((n, 2))
    chords = [
        (40, [52, 59, 62, 66]),
        (36, [48, 55, 59, 62]),
        (43, [55, 62, 66, 69]),
        (38, [50, 57, 62, 64]),
    ]
    for b in range(int(total_sec / bar) + 1):
        s = b * bar
        root, notes = chords[b % len(chords)]
        put(pads, pad(notes, bar, cutoff=1350, a=0.25, r=0.5, gain=0.45), s)
        put(low, bass(root, bar * 0.85, 0.42), s)
        for i in range(8):
            put(arps, stereo(pluck(notes[i % 4] + 12, 0.38, bright=2400, gain=0.09), pan=0.3 * np.sin(i)), s + i * beat * 0.5)
        if b >= 1:
            put(drums, kick(0.50, 0.75), s)
            put(drums, clap(0.22), s + 2.0 * beat)
            for i in range(8):
                put(drums, hat(0.32 if i % 2 else 0.18, seed=20 + i), s + i * beat * 0.5)
    mix = reverb(pads, 2.4, 0.30) + reverb(delay(arps, beat * 0.75, 0.32), 2.0, 0.32) + reverb(drums, 0.9, 0.08) + low
    mix = mix[: secs(total_sec)]
    mix *= env(len(mix), 0.8, 2.2)[:, None]
    return master(mix)


if __name__ == "__main__":
    print("Generating lively Twin launch audio...")
    vo = build_vo()
    # Align Brand drop dynamically with launch-hook duration (+ ~0.8s margin)
    drop_s = round(vo["launch-hook"]["duration"] + 0.95, 2)
    save_wav(AUDIO / "launch-music.wav", build_launch_music(54.0, drop_sec=drop_s))
    print(f"  mus launch-music.wav  54.0s @ 144 bpm (drop @ {drop_s:.2f}s)")
    save_wav(AUDIO / "walk-music.wav", build_walk_music(165.0))
    print("  mus walk-music.wav   165.0s @ 104 bpm")
    build_sfx()
    print("Done.")
