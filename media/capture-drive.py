#!/usr/bin/env python3
"""Capture true 2x Retina footage directly from the real Twin menu bar app (--drive)."""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
OUT_DIR = ROOT / "public" / "footage"
STILLS_DIR = OUT_DIR / "stills"
DRIVE_BIN = Path.home() / ".local/state/twin/drive-target/release/twin-app"


def make_env(tmp: Path, mock_pairing: str | None = None) -> dict[str, str]:
    stub_bin = tmp / "bin"
    stub_bin.mkdir(parents=True, exist_ok=True)

    # Keep private machine names out of the pairing QR code.
    for name in ("hostname", "scutil"):
        p = stub_bin / name
        p.write_text("#!/bin/sh\necho twin-demo\n")
        p.chmod(p.stat().st_mode | stat.S_IXUSR)

    # Stub scrcpy & dmb so nothing ever launches on Ovi's screen.
    scrcpy = stub_bin / "scrcpy"
    scrcpy.write_text("#!/bin/sh\necho 'scrcpy 3.1'\n")
    scrcpy.chmod(scrcpy.stat().st_mode | stat.S_IXUSR)

    dmb = stub_bin / "dmb"
    dmb.write_text('#!/bin/sh\necho \'{"devices":[]}\'\n')
    dmb.chmod(dmb.stat().st_mode | stat.S_IXUSR)

    # Demo AVDs matching Twin's website/OG showcase.
    avd_home = tmp / "avd"
    avd_home.mkdir(parents=True, exist_ok=True)
    for avd in ("Medium_Phone", "Pixel_9_Pro", "Pixel_Tablet"):
        d = avd_home / f"{avd}.avd"
        d.mkdir(exist_ok=True)
        (avd_home / f"{avd}.ini").write_text(f"path={d}\ntarget=android-35\n")

    # Seed config so Side by side is enabled and night theme + gradients are active from frame 0.
    cfg = tmp / "seed-config.toml"
    cfg.write_text('side_by_side = true\ntheme = "night"\ngradients = true\nagent_ui = true\n')

    env = os.environ.copy()
    env["PATH"] = f"{stub_bin}:{env.get('PATH', '')}"
    env["ANDROID_AVD_HOME"] = str(avd_home)
    env["TWIN_DMB"] = str(dmb)
    env["TWIN_DRIVE_CONFIG"] = str(cfg)
    env["TWIN_DEMO_DEVICES"] = "1"
    if mock_pairing:
        env["TWIN_MOCK_PAIRING"] = mock_pairing
    else:
        env.pop("TWIN_MOCK_PAIRING", None)
    return env


def run_drive_session(
    tmp: Path,
    name: str,
    commands: list[str],
    mock_pairing: str | None = None,
) -> Path:
    sock = Path(f"/tmp/twin-media-{os.getpid()}-{name}.sock")
    if sock.exists():
        sock.unlink()
    env = make_env(tmp / name, mock_pairing=mock_pairing)
    server = subprocess.Popen(
        [str(DRIVE_BIN), "--drive", str(sock)],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    try:
        deadline = time.time() + 15
        while not sock.exists():
            if server.poll() is not None:
                out = server.stdout.read() if server.stdout else ""
                raise RuntimeError(f"drive server exited early:\n{out}")
            if time.time() > deadline:
                raise TimeoutError("timed out waiting for drive socket")
            time.sleep(0.05)

        # Wait in real wall-clock time for initial background adb + simctl discovery
        # to finish, then step the UI so Devices renders the full list from frame 0.
        time.sleep(4.5)
        script = "\n".join(["wait 500"] + commands + ["quit"]) + "\n"
        res = subprocess.run(
            [str(DRIVE_BIN), "drive", str(sock), "-"],
            input=script,
            text=True,
            capture_output=True,
            env=env,
            check=True,
        )
        print(f"[{name}] commands ok ({len(commands)} steps)")
        if res.stderr.strip():
            print(res.stderr.strip())
    finally:
        server.wait(timeout=10)
        if sock.exists():
            sock.unlink()
    return tmp / f"rec-{name}"


def frames_to_mp4(rec_dir: Path, out_mp4: Path, bg_hex: str = "0b0c0e") -> None:
    """Encode recorded 60fps PNGs (with alpha) over solid brand ground into crisp 30fps H.264 MP4."""
    frames = sorted(rec_dir.glob("*.png"))
    if not frames:
        raise RuntimeError(f"No frames recorded in {rec_dir}")

    # Use recorded times.txt when present for exact real-time playback speed,
    # otherwise fall back to 60 fps sequence.
    times_file = rec_dir / "times.txt"
    concat_file = rec_dir / "frames.txt"
    if times_file.exists():
        ts = [float(line.strip()) for line in times_file.read_text().splitlines() if line.strip()]
    else:
        ts = [i / 60.0 for i in range(len(frames))]
    n = min(len(frames), len(ts))
    lines = []
    for i in range(n):
        dur = (ts[i + 1] - ts[i]) if i + 1 < n else (1.0 / 60.0)
        dur = max(0.008, min(dur, 2.0))
        lines.append(f"file '{frames[i]}'")
        lines.append(f"duration {dur:.5f}")
    lines.append(f"file '{frames[n - 1]}'")
    concat_file.write_text("\n".join(lines) + "\n")

    vf = (
        f"format=rgba,"
        f"split[fg][bgsrc];"
        f"[bgsrc]drawbox=x=0:y=0:w=iw:h=ih:color=#{bg_hex}@1:t=fill[bg];"
        f"[bg][fg]overlay=shortest=1:format=auto,"
        f"scale=trunc(iw/2)*2:trunc(ih/2)*2,"
        f"fps=30,format=yuv420p"
    )
    cmd = [
        "ffmpeg",
        "-y",
        "-f",
        "concat",
        "-safe",
        "0",
        "-i",
        str(concat_file),
        "-vf",
        vf,
        "-c:v",
        "libx264",
        "-preset",
        "slow",
        "-crf",
        "14",
        "-pix_fmt",
        "yuv420p",
        "-movflags",
        "+faststart",
        str(out_mp4),
    ]
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    probe = subprocess.check_output(
        [
            "ffprobe",
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "stream=width,height,duration",
            "-of",
            "csv=p=0",
            str(out_mp4),
        ],
        text=True,
    ).strip()
    print(f"  encoded {out_mp4.name}: {probe} ({len(frames)} src frames)")


def main() -> None:
    if not DRIVE_BIN.exists():
        raise SystemExit(f"Drive binary missing: {DRIVE_BIN}")
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    STILLS_DIR.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="twin-media-drive-") as td:
        tmp = Path(td)

        # 1. Menu bar popover tour (Devices -> Pair -> Logs -> Settings -> Devices)
        rec1 = tmp / "rec-popover"
        run_drive_session(
            tmp,
            "popover",
            [
                "theme night",
                "gradients on",
                "wait 2000",
                "leave",
                f"shot {STILLS_DIR / 'pop-devices.png'}",
                f"record {rec1}",
                "wait 1500",
                "hover 210 175",
                "wait 450",
                "glide 356 175 400",
                "wait 600",
                "glide 162 97 420",
                "click 162 97",
                "wait 2100",
                "glide 257 97 380",
                "click 257 97",
                "wait 1500",
                "glide 351 97 380",
                "click 351 97",
                "wait 1900",
                "leave",
                f"shot {STILLS_DIR / 'pop-settings.png'}",
                "glide 68 97 480",
                "click 68 97",
                "leave",
                "wait 1600",
                "stop",
            ],
        )
        frames_to_mp4(rec1, OUT_DIR / "01-popover.mp4")

        # 2. Wireless QR pairing flow (QR -> simulated scan -> connecting -> paired)
        rec2 = tmp / "rec-pair"
        run_drive_session(
            tmp,
            "pair",
            [
                "theme night",
                "gradients on",
                "wait 1800",
                "leave",
                f"record {rec2}",
                "wait 700",
                "glide 162 97 350",
                "click 162 97",
                "leave",
                "wait 900",
                f"shot {STILLS_DIR / 'pair-qr.png'}",
                "wait 2600",
                "wait 2600",
                "stop",
            ],
            mock_pairing="success:2.8",
        )
        frames_to_mp4(rec2, OUT_DIR / "02-pair.mp4")

        # 3. Detached window mode (860x600 @2x = 1720x1200)
        rec3 = tmp / "rec-window"
        run_drive_session(
            tmp,
            "window",
            [
                "theme night",
                "gradients on",
                "window on",
                "wait 2000",
                "leave",
                f"shot {STILLS_DIR / 'win-devices.png'}",
                f"record {rec3}",
                "wait 1700",
                "glide 100 150 420",
                "click 100 150",
                "wait 1900",
                "glide 100 230 420",
                "click 100 230",
                "leave",
                "wait 1800",
                f"shot {STILLS_DIR / 'win-settings.png'}",
                "glide 100 110 420",
                "click 100 110",
                "leave",
                "wait 1500",
                "stop",
            ],
        )
        frames_to_mp4(rec3, OUT_DIR / "03-window.mp4")


if __name__ == "__main__":
    main()
