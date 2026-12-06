#!/usr/bin/env node
/**
 * Generate Twin's 5 Product Hunt / social gallery slides (1270x760 @2x = 2540x1520)
 * plus the 1200x630 Open Graph / social preview card (og.png), aligned 1:1 with
 * the rewritten landing page and 4K launch video:
 * - Domain-warped emerald-green & cyan website clouds over deep #111113 obsidian
 * - Website two-tone pure-white lead + strictly two-color oblique gradient punchlines with layered depth shadow
 * - Bright semi-transparent white supporting copy (zero muddy gray)
 * - Value-first order: 1 Hero -> 2 Capture -> 3 CLI & AI agents -> 4 Wireless QR pair -> 5 Device hub
 */
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'

const ROOT = path.dirname(fileURLToPath(import.meta.url))
const OUT = path.join(ROOT, 'out', 'social')
const STILLS = path.join(ROOT, 'public', 'footage', 'stills')
const ASSETS = path.join(ROOT, 'public', 'assets')

function findChromium() {
  const pw = path.join(os.homedir(), 'Library/Caches/ms-playwright')
  if (fs.existsSync(pw)) {
    for (const d of fs.readdirSync(pw).sort().reverse()) {
      for (const rel of [
        'chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',
        'chrome-headless-shell-mac-arm64/chrome-headless-shell',
      ]) {
        const p = path.join(pw, d, rel)
        if (fs.existsSync(p)) return p
      }
    }
  }
  const sys = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
  return fs.existsSync(sys) ? sys : undefined
}

const dataUri = (filePath) => {
  const ext = path.extname(filePath).slice(1)
  const mime = ext === 'webp' ? 'image/webp' : ext === 'jpg' ? 'image/jpeg' : 'image/png'
  return `data:${mime};base64,${fs.readFileSync(filePath).toString('base64')}`
}

const TWIN_SVG = (size = 24) => `
<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round">
  <path d="M3 8V6.5A1.5 1.5 0 0 1 4.5 5H17a4 4 0 0 1 4 4v6.5A3.5 3.5 0 0 1 17.5 19H14" stroke="#5ec8f0"/>
  <path d="M3 12.5c3.6 0 6.5 2.9 6.5 6.5" stroke="#3ddc84"/>
  <path d="M3 16.5c1.4 0 2.5 1.1 2.5 2.5" stroke="#3ddc84"/>
</svg>`

const CURSOR_SVG = `
<svg width="20" height="20" viewBox="0 0 24 24" style="position:absolute; left:142px; top:160px; filter:drop-shadow(0 2px 3px rgba(0,0,0,0.5)); z-index:20;">
  <path d="M5 3.2L5 18.6L8.9 14.9L11.7 20.6L14.2 19.4L11.4 13.7L16.8 13.7L5 3.2Z" fill="#111113" stroke="#ffffff" stroke-width="1.6" stroke-linejoin="round"/>
</svg>`

const CLOUD_SCRIPT = `
<script>
(() => {
  const cv = document.getElementById('clouds');
  if (!cv) return;
  const ctx = cv.getContext('2d');
  const w = cv.width, h = cv.height;
  const img = ctx.createImageData(w, h);
  const data = img.data;
  const fract = (x) => x - Math.floor(x);
  const hash2 = (x, y) => fract(Math.sin(x * 127.1 + y * 311.7) * 43758.5453123);
  const smoothstep = (e0, e1, x) => { const t = Math.max(0, Math.min(1, (x - e0) / (e1 - e0))); return t * t * (3 - 2 * t); };
  const noise2 = (px, py) => {
    const ix = Math.floor(px), iy = Math.floor(py);
    const fx = px - ix, fy = py - iy;
    const ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy);
    const a = hash2(ix, iy), b = hash2(ix + 1, iy), c0 = hash2(ix, iy + 1), d = hash2(ix + 1, iy + 1);
    return a + (b - a) * ux + (c0 - a) * uy + (a - b - c0 + d) * ux * uy;
  };
  const fbm = (px, py) => {
    let v = 0, a = 0.5, x = px, y = py;
    for (let i = 0; i < 5; i++) { v += a * noise2(x, y); x *= 2.03; y *= 2.03; a *= 0.5; }
    return v;
  };
  const seed = Number(cv.dataset.seed || '0');
  const t = 0.54 + seed * 0.22;
  const aspect = w / h;
  const ax = 0.68 + 0.05 * Math.sin(t * 2.6);
  const ay = 0.50 - 0.05 * Math.cos(t * 2.0);
  const bx = 0.86 + 0.05 * Math.cos(t * 2.2);
  const by = 0.76 - 0.05 * Math.sin(t * 2.8);
  let p = 0;
  for (let y = 0; y < h; y++) {
    const uvY = y / h;
    for (let x = 0; x < w; x++) {
      const uvX = x / w;
      const qx = uvX * aspect, qy = 1.0 - uvY;
      const wx = fbm(qx * 1.4 + t, qy * 1.4 + t);
      const wy = fbm(qx * 1.4 - t + 3.7, qy * 1.4 - t + 3.7);
      const field = fbm(qx * 1.8 + wx * 1.6 + t * 0.7, qy * 1.8 + wy * 1.6 - t * 0.4);
      const glowA = Math.pow(smoothstep(0.64, 0.0, Math.hypot(uvX - ax, uvY - ay)), 1.25);
      const glowB = Math.pow(smoothstep(0.56, 0.0, Math.hypot(uvX - bx, uvY - by)), 1.25);
      const fA = 0.25 + 0.75 * smoothstep(0.18, 0.82, field);
      const fB = 0.22 + 0.78 * smoothstep(0.18, 0.82, field);
      const gCloud = glowA * fA * 0.56;
      const cCloud = glowB * fB * 0.44;
      const dither = (hash2(x * 1.13, y * 1.37) - 0.5) * 0.7;
      const r = 17 + 61.2 * gCloud + 94.35 * cCloud + dither;
      const g = 17 + 219.3 * gCloud + 198.9 * cCloud + dither;
      const b = 19 + 132.6 * gCloud + 239.7 * cCloud + dither;
      data[p++] = r < 0 ? 0 : r > 255 ? 255 : r;
      data[p++] = g < 0 ? 0 : g > 255 ? 255 : g;
      data[p++] = b < 0 ? 0 : b > 255 ? 255 : b;
      data[p++] = 255;
    }
  }
  ctx.putImageData(img, 0, 0);
})();
</script>`

const baseCss = (w, h) => `
* { box-sizing: border-box; margin: 0; padding: 0; }
html, body {
  width: ${w}px;
  height: ${h}px;
  overflow: hidden;
  background: #111113;
  color: #ffffff;
  font-family: Inter, -apple-system, BlinkMacSystemFont, sans-serif;
  -webkit-font-smoothing: antialiased;
}
.canvas {
  position: relative;
  width: ${w}px;
  height: ${h}px;
  overflow: hidden;
  background: #111113;
}
#clouds {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  display: block;
}
.brand-row {
  display: flex;
  align-items: center;
  gap: 12px;
}
.brand-name {
  font-size: 28px;
  font-weight: 800;
  letter-spacing: -0.03em;
  color: #ffffff;
}
.lead {
  color: #ffffff;
  text-shadow: 0 6px 22px rgba(0, 0, 0, 0.55);
}
.grad {
  display: inline-block;
  padding-bottom: 0.06em;
  background-image: linear-gradient(115deg, #3ddc84 0%, #5ec8f0 100%);
  -webkit-background-clip: text;
  background-clip: text;
  color: transparent;
  filter: drop-shadow(0 8px 20px rgba(0, 0, 0, 0.62)) drop-shadow(0 0 26px rgba(61, 220, 132, 0.24));
}
.muted { color: rgba(255, 255, 255, 0.80); }
.dim { color: rgba(255, 255, 255, 0.66); }
.mono { font-family: "JetBrains Mono", ui-monospace, SFMono-Regular, monospace; }
.header {
  position: absolute;
  left: 64px;
  right: 64px;
  top: 38px;
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 24px;
  z-index: 2;
}
.header h1 {
  font-size: 36px;
  font-weight: 800;
  letter-spacing: -0.038em;
  line-height: 1.06;
}
.hints {
  display: flex;
  gap: 22px;
  font-size: 15.5px;
  font-weight: 600;
  color: rgba(255, 255, 255, 0.78);
  white-space: nowrap;
}
.titlebar {
  position: absolute;
  top: -31px;
  left: 0;
  width: 268px;
  height: 25px;
  border-radius: 8px;
  background: rgba(42, 42, 46, 0.9);
  backdrop-filter: blur(18px);
  -webkit-backdrop-filter: blur(18px);
  border: 1px solid rgba(255, 255, 255, 0.14);
  box-shadow: inset 0 1px 0 rgba(255, 255, 255, 0.10);
  display: flex;
  align-items: center;
  justify-content: center;
}
.titlebar .dots {
  position: absolute;
  left: 9px;
  display: flex;
  gap: 7px;
}
.titlebar .dots span {
  width: 10px;
  height: 10px;
  border-radius: 5px;
}
.titlebar .t {
  font-size: 12px;
  font-weight: 600;
  color: rgba(255, 255, 255, 0.80);
}
.menubar {
  position: absolute;
  left: 0;
  right: 0;
  top: 0;
  height: 32px;
  background: rgba(28, 28, 31, 0.88);
  border-bottom: 1px solid rgba(255, 255, 255, 0.09);
  z-index: 10;
}
`

const wrapHtml = (seed, body, w = 1270, h = 760) => `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800&family=JetBrains+Mono:wght@400;500;600&display=swap" rel="stylesheet">
<style>${baseCss(w, h)}</style>
</head>
<body>
  <div class="canvas">
    <canvas id="clouds" width="${Math.round(w * 0.4)}" height="${Math.round(h * 0.4)}" data-seed="${seed}"></canvas>
    ${body}
  </div>
  ${CLOUD_SCRIPT}
</body>
</html>`

function buildSlides() {
  const android = dataUri(path.join(ASSETS, 'hero-android.webp'))
  const iphone = dataUri(path.join(ASSETS, 'hero-iphone.webp'))
  const pairQr = dataUri(path.join(STILLS, 'pair-qr.png'))
  const popDevices = dataUri(path.join(STILLS, 'pop-devices.png'))
  const winDevices = dataUri(path.join(STILLS, 'win-devices.png'))
  const capRec = dataUri(path.join(STILLS, 'capture-recording.png'))
  const capRecent = dataUri(path.join(STILLS, 'capture-recent.png'))

  // 1. Hero: Physical Android & iPhone live at 60 fps (including the EU)
  const ph1 = wrapHtml(0, `
    <div style="position:absolute; left:68px; top:0; bottom:0; width:585px; display:flex; flex-direction:column; justify-content:center; gap:22px; z-index:2;">
      <div class="brand-row">
        ${TWIN_SVG(34)}
        <span class="brand-name">Twin</span>
      </div>
      <h1 style="font-size:45px; font-weight:800; letter-spacing:-0.04em; line-height:1.05;">
        <span class="lead">Physical Android &amp; iPhone,</span><br><span class="grad">live at 60 fps.</span>
      </h1>
      <p class="muted" style="font-size:20px; line-height:1.46; max-width:530px;">
        Touch, type, and paste side by side in one borderless window—even in the EU.
      </p>
      <div class="mono" style="max-width:550px; background:linear-gradient(180deg,#2a2a2c 0%,#1f1f21 60%,#1b1b1d 100%); border:1px solid rgba(255,255,255,0.10); border-radius:13px; padding:16px 20px; font-size:14px; line-height:1.72; box-shadow:inset 0 1px 0 rgba(225,230,245,0.16), 0 12px 30px rgba(0,0,0,0.42);">
        <div><span style="color:#3ddc84;">$</span> twin shot both</div>
        <div style="color:#5ec8f0; padding-left:18px;">~/Downloads/qa/2026-12-06/18.04.12 both.png</div>
        <div style="margin-top:6px;"><span style="color:#5ec8f0;">$</span> twin iphone ui --json</div>
        <div class="muted" style="padding-left:18px;">[{ "index": 0, "label": "Send", "traits": "Button" }]</div>
      </div>
      <div style="display:flex; gap:24px; font-size:15.5px; font-weight:600; padding-top:14px; border-top:1px solid rgba(255,255,255,0.14);">
        <span style="color:#3ddc84;">iOS and Android</span>
        <span style="color:#5ec8f0;">USB and Wi-Fi</span>
        <span class="muted">60+ FPS</span>
        <span class="muted">Open Source</span>
      </div>
    </div>

    <div style="position:absolute; right:58px; top:98px; display:flex; gap:14px; align-items:center; z-index:2;">
      <div style="position:relative; width:268px; height:596px;">
        <div class="titlebar">
          <div class="dots">
            <span style="background:#ff5e57;"></span>
            <span style="background:#ffbd2e;"></span>
            <span style="background:#29c740;"></span>
          </div>
          <span class="t">Pixel 10 Pro</span>
        </div>
        <div style="width:268px; height:596px; border-radius:36px; overflow:hidden; box-shadow:0 0 0 1px rgba(255,255,255,0.16);">
          <img src="${android}" style="width:100%; height:100%; object-fit:cover;">
        </div>
        ${CURSOR_SVG}
      </div>
      <div style="width:276px; height:596px; border-radius:38px; overflow:hidden; box-shadow:0 0 0 1px rgba(255,255,255,0.16);">
        <img src="${iphone}" style="width:100%; height:100%; object-fit:cover;">
      </div>
    </div>`)

  // 2. Zero-permission 60 fps Capture & inline Trim
  const ph2 = wrapHtml(2, `
    <div class="header" style="left:58px; right:58px; top:30px;">
      <h1 style="font-size:35px;"><span class="lead">PR-ready bug clips, </span><span class="grad">zero permission prompts.</span></h1>
      <div class="hints">
        <span style="color:#3ddc84;">Phone-res PNG</span>
        <span style="color:#5ec8f0;">60 fps MP4</span>
        <span>Inline trim</span>
      </div>
    </div>

    <div style="position:absolute; left:40px; right:40px; top:94px; bottom:24px; display:flex; justify-content:center; gap:56px; align-items:flex-start; z-index:2;">
      <div style="display:flex; flex-direction:column; align-items:center; gap:10px; height:100%;">
        <img src="${capRec}" style="height:604px; width:auto; display:block;">
        <div class="muted" style="font-size:15px; font-weight:500;">Encodes Twin's own frames—live touch dots, no Screen Recording prompt</div>
      </div>

      <div style="display:flex; flex-direction:column; align-items:center; gap:10px; height:100%;">
        <img src="${capRecent}" style="height:604px; width:auto; display:block;">
        <div class="muted" style="font-size:15px; font-weight:500;">Trim inline inside the toast or drag straight into PRs and Slack</div>
      </div>
    </div>`)

  // 3. CLI & AI agents on real hardware (truthful apple/hid/src/ui.rs Element JSON)
  const ph3 = wrapHtml(3, `
    <div class="header">
      <h1><span class="lead">Give AI agents </span><span class="grad">eyes on real hardware.</span></h1>
      <div class="hints">
        <span style="color:#3ddc84;">Fast Unix socket</span>
        <span style="color:#5ec8f0;">VoiceOver UI JSON</span>
        <span>macOS &amp; Linux CLI</span>
      </div>
    </div>

    <div style="position:absolute; left:64px; right:64px; top:112px; border-radius:16px; overflow:hidden; background:linear-gradient(180deg,#2a2a2c 0%,#1f1f21 60%,#1b1b1d 100%); border:1px solid rgba(255,255,255,0.11); box-shadow:inset 0 1px 0 rgba(225,230,245,0.18), 0 18px 46px rgba(0,0,0,0.48); z-index:2;">
      <div style="height:38px; background:rgba(0,0,0,0.22); border-bottom:1px solid rgba(255,255,255,0.08); position:relative; display:flex; align-items:center; justify-content:center;">
        <div style="position:absolute; left:16px; display:flex; gap:8px;">
          <span style="width:11px; height:11px; border-radius:6px; background:#ff5f57;"></span>
          <span style="width:11px; height:11px; border-radius:6px; background:#febc2e;"></span>
          <span style="width:11px; height:11px; border-radius:6px; background:#28c840;"></span>
        </div>
        <span class="mono dim" style="font-size:13px;">twin cli</span>
      </div>

      <div class="mono" style="padding:28px 34px 30px; font-size:17.5px; line-height:1.76;">
        <div><span style="color:#3ddc84;">$</span> twin status --json</div>
        <div class="muted" style="padding-left:20px; font-size:15.5px;">{"android":[{"model":"Pixel 10 Pro","wifi":true,"os":"16"}],"iphone":[{"name":"iPhone","os":"27"}]}</div>

        <div style="margin-top:14px;"><span style="color:#3ddc84;">$</span> twin shot both</div>
        <div style="color:#5ec8f0; padding-left:20px;">~/Downloads/qa/2026-12-06/18.04.12 both.png</div>

        <div style="margin-top:14px;"><span style="color:#3ddc84;">$</span> twin record start both &amp;&amp; sleep 4 &amp;&amp; twin record stop</div>
        <div style="color:#5ec8f0; padding-left:20px;">~/Downloads/qa/2026-12-06/18.04.17 both.mp4</div>

        <div style="margin-top:14px;"><span style="color:#5ec8f0;">$</span> twin iphone ui --json</div>
        <div class="muted" style="padding-left:20px; font-size:15px;">
          <div>[{ <span style="color:#3ddc84;">"index"</span>: <span style="color:#ffffff;">0</span>, <span style="color:#3ddc84;">"label"</span>: <span style="color:#ffffff;">"Savings"</span>, <span style="color:#3ddc84;">"traits"</span>: <span style="color:#ffffff;">"Header"</span>, <span style="color:#3ddc84;">"caption"</span>: <span style="color:#ffffff;">"Savings, Heading"</span> },</div>
          <div>&nbsp;{ <span style="color:#3ddc84;">"index"</span>: <span style="color:#ffffff;">1</span>, <span style="color:#3ddc84;">"label"</span>: <span style="color:#ffffff;">"Send"</span>, <span style="color:#3ddc84;">"traits"</span>: <span style="color:#ffffff;">"Button"</span>, <span style="color:#3ddc84;">"identifier"</span>: <span style="color:#ffffff;">"send_btn"</span> },</div>
          <div>&nbsp;{ <span style="color:#3ddc84;">"index"</span>: <span style="color:#ffffff;">2</span>, <span style="color:#3ddc84;">"label"</span>: <span style="color:#ffffff;">"Receive"</span>, <span style="color:#3ddc84;">"traits"</span>: <span style="color:#ffffff;">"Button"</span>, <span style="color:#3ddc84;">"identifier"</span>: <span style="color:#ffffff;">"recv_btn"</span> }]</div>
        </div>
      </div>
    </div>

    <div style="position:absolute; left:64px; right:64px; bottom:46px; display:flex; justify-content:space-between; border-top:1px solid rgba(255,255,255,0.14); padding-top:18px; font-size:17px; font-weight:600; z-index:2;">
      <span style="color:#3ddc84;">Captures over local socket</span>
      <span style="color:#5ec8f0;">VoiceOver UI tree over USB</span>
      <span class="muted">Ready for AI agents, scripts, and CI</span>
    </div>`)

  // 4. Wireless Android QR pairing
  const ph4 = wrapHtml(1, `
    <div style="position:absolute; left:76px; top:0; bottom:0; width:580px; display:flex; flex-direction:column; justify-content:center; gap:24px; z-index:2;">
      <div class="brand-row" style="gap:10px;">
        ${TWIN_SVG(24)}
        <span style="font-size:17px; font-weight:700; color:#3ddc84; letter-spacing:0.02em; text-transform:uppercase;">Wireless pairing</span>
      </div>
      <h1 style="font-size:56px; font-weight:800; letter-spacing:-0.04em; line-height:1.04;">
        <span class="lead">Wireless Android,</span><br><span class="grad">in one QR scan.</span>
      </h1>
      <p class="muted" style="font-size:21px; line-height:1.46;">
        Scan from Wireless debugging—no cables or SDK setup. Twin discovers and reconnects on its own.
      </p>
      <div style="display:flex; gap:28px; margin-top:6px; padding-top:20px; border-top:1px solid rgba(255,255,255,0.14); font-size:16.5px; font-weight:600;">
        <span style="color:#3ddc84;">Bundled adb</span>
        <span style="color:#5ec8f0;">mDNS discovery</span>
        <span class="muted">Auto-reconnect</span>
      </div>
    </div>

    <div style="position:absolute; right:112px; top:76px; width:416px; height:608px; z-index:2;">
      <img src="${pairQr}" style="width:100%; height:100%; object-fit:contain;">
    </div>`)

  // 5. Unified device hub in menu bar & detached Dock window
  const popLeft = 398
  const popW = 356
  const trayX = popLeft + popW / 2
  const ph5 = wrapHtml(4, `
    <div class="menubar">
      <div style="position:absolute; left:${trayX - 16}px; top:4px; display:flex; align-items:center; gap:14px;">
        <div style="display:grid; place-items:center; width:32px; height:23px; border-radius:6px; background:rgba(255,255,255,0.18); border:1px solid rgba(255,255,255,0.18);">
          ${TWIN_SVG(16)}
        </div>
        <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="rgba(255,255,255,0.8)" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">
          <path d="M5 12.55a11 11 0 0 1 14.08 0"/>
          <path d="M8.53 16.11a6 6 0 0 1 6.95 0"/>
          <circle cx="12" cy="19.5" r="1" fill="rgba(255,255,255,0.8)"/>
        </svg>
        <span style="font-size:13px; font-weight:500; color:rgba(255,255,255,0.84);">Thu 18:04</span>
      </div>
    </div>

    <div style="position:absolute; left:48px; top:32px; bottom:0; width:332px; display:flex; flex-direction:column; justify-content:center; gap:20px; z-index:2;">
      <h1 style="font-size:38px; font-weight:800; letter-spacing:-0.04em; line-height:1.06;">
        <span class="lead">One device hub,</span><br><span class="grad">in your menu bar.</span>
      </h1>
      <p class="muted" style="font-size:18.5px; line-height:1.48;">
        Physical phones, AVDs, and iOS simulators together—or detach to your Dock.
      </p>
      <div style="display:flex; flex-direction:column; gap:10px; border-top:1px solid rgba(255,255,255,0.14); padding-top:16px; margin-top:4px; font-size:16px; font-weight:600;">
        <span style="color:#3ddc84;">One-click side by side</span>
        <span style="color:#5ec8f0;">Detach to Dock</span>
      </div>
    </div>

    <div style="position:absolute; left:${popLeft}px; top:36px; width:${popW}px; height:519px; z-index:2;">
      <img src="${popDevices}" style="width:100%; height:100%; object-fit:contain;">
    </div>

    <div style="position:absolute; right:48px; top:166px; width:446px; display:flex; flex-direction:column; gap:18px; z-index:2;">
      <div style="width:446px; height:311px; border-radius:12px; overflow:hidden; border:1px solid rgba(255,255,255,0.12); box-shadow:0 12px 32px rgba(0,0,0,0.48);">
        <img src="${winDevices}" style="width:100%; height:100%; object-fit:cover;">
      </div>
      <div style="display:flex; justify-content:space-between; border-top:1px solid rgba(255,255,255,0.14); padding-top:14px; font-size:15.5px;">
        <span style="font-weight:600; color:#ffffff;">Open as window</span>
        <span class="muted">Stays in your Dock</span>
      </div>
    </div>`)

  // Open Graph / social preview card (1200x630) matching the latest landing page and launch video
  const og = wrapHtml(0, `
    <div style="position:absolute; left:60px; top:0; bottom:0; width:585px; display:flex; flex-direction:column; justify-content:center; gap:20px; z-index:2;">
      <div class="brand-row">
        ${TWIN_SVG(34)}
        <span class="brand-name" style="font-size:30px;">Twin</span>
      </div>
      <h1 style="font-size:44px; font-weight:800; letter-spacing:-0.04em; line-height:1.05;">
        <span class="lead">Physical Android &amp; iPhone,</span><br><span class="grad">live at 60 fps.</span>
      </h1>
      <p class="muted" style="font-size:21px; line-height:1.46;">
        Touch, type, paste, and record PR clips in one Mac window—even in the EU.
      </p>
      <div style="display:flex; gap:22px; font-size:15.5px; font-weight:600; padding-top:16px; border-top:1px solid rgba(255,255,255,0.14);">
        <span style="color:#3ddc84;">iOS and Android</span>
        <span style="color:#5ec8f0;">USB and Wi-Fi</span>
        <span class="muted">60+ FPS</span>
        <span class="muted">Open Source</span>
      </div>
    </div>

    <div style="position:absolute; right:52px; top:82px; display:flex; gap:14px; align-items:center; z-index:2;">
      <div style="position:relative; width:222px; height:494px;">
        <div class="titlebar" style="width:222px; top:-29px; height:23px;">
          <div class="dots" style="left:8px; gap:6px;">
            <span style="width:9px; height:9px; background:#ff5e57;"></span>
            <span style="width:9px; height:9px; background:#ffbd2e;"></span>
            <span style="width:9px; height:9px; background:#29c740;"></span>
          </div>
          <span class="t" style="font-size:11px;">Pixel 10 Pro</span>
        </div>
        <div style="width:222px; height:494px; border-radius:30px; overflow:hidden; box-shadow:0 0 0 1px rgba(255,255,255,0.16);">
          <img src="${android}" style="width:100%; height:100%; object-fit:cover;">
        </div>
      </div>
      <div style="width:229px; height:494px; border-radius:32px; overflow:hidden; box-shadow:0 0 0 1px rgba(255,255,255,0.16);">
        <img src="${iphone}" style="width:100%; height:100%; object-fit:cover;">
      </div>
    </div>`, 1200, 630)

  return {
    slides: [
      ['ph-1-hero.png', ph1],
      ['ph-2-capture.png', ph2],
      ['ph-3-cli.png', ph3],
      ['ph-4-pair.png', ph4],
      ['ph-5-menubar.png', ph5],
    ],
    og,
  }
}

async function main() {
  fs.mkdirSync(OUT, { recursive: true })
  // Remove any legacy slide filenames before writing the value-first gallery
  for (const f of fs.readdirSync(OUT)) {
    if (f.startsWith('ph-') && f.endsWith('.png')) fs.rmSync(path.join(OUT, f))
  }
  const browser = await chromium.launch({ headless: true, executablePath: findChromium() })
  try {
    const { slides, og } = buildSlides()
    const context = await browser.newContext({
      viewport: { width: 1270, height: 760 },
      deviceScaleFactor: 2,
    })
    const page = await context.newPage()
    for (const [name, html] of slides) {
      await page.setContent(html, { waitUntil: 'networkidle' })
      await page.evaluate(() => document.fonts.ready)
      const dest = path.join(OUT, name)
      await page.screenshot({ path: dest, type: 'png' })
      console.log(`  rendered ${name} (2540x1520 @2x)`)
    }
    await context.close()

    const ogCtx = await browser.newContext({
      viewport: { width: 1200, height: 630 },
      deviceScaleFactor: 1,
    })
    const ogPage = await ogCtx.newPage()
    await ogPage.setContent(og, { waitUntil: 'networkidle' })
    await ogPage.evaluate(() => document.fonts.ready)
    await ogPage.screenshot({ path: path.join(OUT, 'og.png'), type: 'png' })
    console.log('  rendered og.png (1200x630)')
    await ogCtx.close()
  } finally {
    await browser.close()
  }
}

main().catch((err) => {
  console.error(err)
  process.exit(1)
})
