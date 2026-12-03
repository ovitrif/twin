#!/usr/bin/env node
/**
 * Generate Twin's 5 Product Hunt / social gallery slides (1270x760 @2x = 2540x1520)
 * using Playwright Chromium and real 2x Retina Twin captures.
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

const BASE_CSS = `
* { box-sizing: border-box; margin: 0; padding: 0; }
html, body {
  width: 1270px;
  height: 760px;
  overflow: hidden;
  background: #0b0c0e;
  color: #f2f3f5;
  font-family: Inter, -apple-system, BlinkMacSystemFont, sans-serif;
  -webkit-font-smoothing: antialiased;
}
.canvas {
  position: relative;
  width: 1270px;
  height: 760px;
  overflow: hidden;
  background:
    radial-gradient(560px 420px at 22% 20%, rgba(61, 220, 132, 0.10), transparent 70%),
    radial-gradient(620px 460px at 80% 78%, rgba(94, 200, 240, 0.09), transparent 72%),
    #0b0c0e;
}
.brand-row {
  display: flex;
  align-items: center;
  gap: 14px;
}
.logo-plate {
  width: 50px;
  height: 50px;
  border-radius: 13px;
  background: linear-gradient(180deg, #252730 0%, #16181e 100%);
  border: 1px solid rgba(255,255,255,0.12);
  box-shadow: 0 12px 30px rgba(0,0,0,0.5), inset 0 1px 0 rgba(255,255,255,0.12);
  display: grid;
  place-items: center;
}
.brand-name {
  font-size: 28px;
  font-weight: 800;
  letter-spacing: -0.03em;
}
.grad {
  background: linear-gradient(96deg, #3ddc84 0%, #5ec8f0 100%);
  -webkit-background-clip: text;
  background-clip: text;
  color: transparent;
}
.mono { font-family: "JetBrains Mono", ui-monospace, SFMono-Regular, monospace; }
.header {
  position: absolute;
  left: 72px;
  right: 72px;
  top: 44px;
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 24px;
}
.header h1 {
  font-size: 36px;
  font-weight: 800;
  letter-spacing: -0.035em;
  line-height: 1.08;
}
.hints {
  display: flex;
  gap: 24px;
  font-size: 16px;
  font-weight: 500;
  color: #9fa2aa;
  white-space: nowrap;
}
.menubar {
  position: absolute;
  left: 0;
  right: 0;
  top: 0;
  height: 32px;
  background: rgba(18, 19, 22, 0.9);
  border-bottom: 1px solid rgba(255,255,255,0.08);
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 0 20px;
  font-size: 13px;
  color: rgba(242,243,245,0.84);
}
.menubar .left, .menubar .right {
  display: flex;
  align-items: center;
  gap: 18px;
}
.menubar .tray {
  display: grid;
  place-items: center;
  width: 32px;
  height: 22px;
  border-radius: 6px;
  background: rgba(255,255,255,0.14);
  border: 1px solid rgba(255,255,255,0.18);
}
`

const wrapHtml = (body) => `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800&family=JetBrains+Mono:wght@400;500;600&display=swap" rel="stylesheet">
<style>${BASE_CSS}</style>
</head>
<body>${body}</body>
</html>`

function buildSlides() {
  const android = dataUri(path.join(ASSETS, 'hero-android.webp'))
  const iphone = dataUri(path.join(ASSETS, 'hero-iphone.webp'))
  const pairQr = dataUri(path.join(STILLS, 'pair-qr.png'))
  const popDevices = dataUri(path.join(STILLS, 'pop-devices.png'))
  const winDevices = dataUri(path.join(STILLS, 'win-devices.png'))
  const capRec = dataUri(path.join(STILLS, 'capture-recording.png'))
  const capRecent = dataUri(path.join(STILLS, 'capture-recent.png'))

  // 1. Hero: Side-by-side Android & iPhone live control
  const ph1 = wrapHtml(`
  <div class="canvas">
    <div style="position:absolute; left:72px; top:0; bottom:0; width:540px; display:flex; flex-direction:column; justify-content:center; gap:24px;">
      <div class="brand-row">
        <div class="logo-plate">${TWIN_SVG(30)}</div>
        <span class="brand-name">Twin</span>
      </div>
      <h1 style="font-size:56px; font-weight:800; letter-spacing:-0.04em; line-height:1.04;">
        Android &amp; iPhone,<br><span class="grad">driven from your Mac.</span>
      </h1>
      <p style="font-size:19px; line-height:1.5; color:#9fa2aa;">
        Live touch, keyboard, and shared clipboard side by side from your menu bar at 60+ fps. Nothing installed on either phone.
      </p>
      <div class="mono" style="background:#111216; border:1px solid rgba(255,255,255,0.10); border-radius:12px; padding:18px 20px; font-size:14.5px; line-height:1.75; box-shadow:0 18px 44px rgba(0,0,0,0.45);">
        <div><span style="color:#3ddc84;">$</span> twin app</div>
        <div style="color:#9fa2aa; padding-left:18px;">Android Wi-Fi and iPhone USB ready in menu bar</div>
        <div style="margin-top:6px;"><span style="color:#5ec8f0;">$</span> twin shot both</div>
        <div style="color:#5ec8f0; padding-left:18px;">~/Downloads/qa/2026-12-03/18.04.12 both.png</div>
      </div>
      <div style="display:flex; gap:26px; font-size:15px; font-weight:500; color:#8e9199; padding-top:4px;">
        <span style="color:#3ddc84;">Apple silicon</span>
        <span style="color:#5ec8f0;">USB and Wi-Fi</span>
        <span>MIT open source</span>
      </div>
    </div>

    <div style="position:absolute; right:64px; top:82px; display:flex; gap:16px; align-items:center;">
      <div style="width:268px; height:596px; border-radius:36px; overflow:hidden; box-shadow:0 32px 84px rgba(0,0,0,0.75), 0 0 0 1px rgba(255,255,255,0.14);">
        <img src="${android}" style="width:100%; height:100%; object-fit:cover;">
      </div>
      <div style="width:276px; height:596px; border-radius:38px; overflow:hidden; box-shadow:0 32px 84px rgba(0,0,0,0.75), 0 0 0 1px rgba(255,255,255,0.14);">
        <img src="${iphone}" style="width:100%; height:100%; object-fit:cover;">
      </div>
    </div>
  </div>`)

  // 2. Wireless QR Android pairing
  const ph2 = wrapHtml(`
  <div class="canvas">
    <div style="position:absolute; left:86px; top:0; bottom:0; width:560px; display:flex; flex-direction:column; justify-content:center; gap:24px;">
      <div class="brand-row" style="gap:10px;">
        ${TWIN_SVG(24)}
        <span style="font-size:18px; font-weight:700; color:#9fa2aa;">Wireless pairing</span>
      </div>
      <h1 style="font-size:54px; font-weight:800; letter-spacing:-0.04em; line-height:1.05;">
        Pair Android over<br><span class="grad">Wi-Fi in one scan.</span>
      </h1>
      <p style="font-size:19px; line-height:1.52; color:#9fa2aa;">
        Point your camera from Android Wireless debugging. Twin handles mDNS discovery, adb pair, adb connect, and automatic reconnects when Wi-Fi drops.
      </p>
      <div style="display:flex; gap:28px; margin-top:8px; padding-top:20px; border-top:1px solid rgba(255,255,255,0.09); font-size:16px; font-weight:500;">
        <span style="color:#3ddc84;">mDNS discovery</span>
        <span style="color:#5ec8f0;">Auto-reconnect</span>
        <span style="color:#9fa2aa;">Bundled adb</span>
      </div>
    </div>

    <div style="position:absolute; right:116px; top:76px; width:416px; height:608px; filter:drop-shadow(0 30px 72px rgba(0,0,0,0.72));">
      <img src="${pairQr}" style="width:100%; height:100%; object-fit:contain;">
    </div>
  </div>`)

  // 3. Built-in Capture bar, 60 fps recordings & glass popovers
  const ph3 = wrapHtml(`
  <div class="canvas">
    <div class="header">
      <h1>Shoot, record, and trim in place.</h1>
      <div class="hints">
        <span>Phone-res PNG</span>
        <span>60 fps H.264 MP4</span>
        <span>No screen permission</span>
      </div>
    </div>

    <div style="position:absolute; left:72px; right:72px; top:112px; display:flex; justify-content:center; gap:36px; align-items:flex-start;">
      <div style="display:flex; flex-direction:column; gap:10px; align-items:center;">
        <div style="width:486px; height:594px; border-radius:16px; overflow:hidden; border:1px solid rgba(255,255,255,0.09); box-shadow:0 28px 72px rgba(0,0,0,0.68); background:#0b0c0e;">
          <img src="${capRec}" style="width:100%; height:100%; object-fit:contain;">
        </div>
        <div style="font-size:14px; font-weight:500; color:#9fa2aa;">Red outer ring stays out of the video with live touch dots</div>
      </div>

      <div style="display:flex; flex-direction:column; gap:10px; align-items:center;">
        <div style="width:486px; height:594px; border-radius:16px; overflow:hidden; border:1px solid rgba(255,255,255,0.09); box-shadow:0 28px 72px rgba(0,0,0,0.68); background:#0b0c0e;">
          <img src="${capRecent}" style="width:100%; height:100%; object-fit:contain;">
        </div>
        <div style="font-size:14px; font-weight:500; color:#9fa2aa;">Recent captures popover, saved thumbnail toast, and inline trim</div>
      </div>
    </div>
  </div>`)

  // 4. Scriptable CLI for terminals & AI agents
  const ph4 = wrapHtml(`
  <div class="canvas">
    <div class="header">
      <h1>Scriptable CLI for scripts and agents.</h1>
      <div class="hints">
        <span>Local capture socket</span>
        <span>VoiceOver UI tree</span>
        <span>Linux Android CLI</span>
      </div>
    </div>

    <div style="position:absolute; left:72px; right:72px; top:118px; border-radius:16px; overflow:hidden; background:#111216; border:1px solid rgba(255,255,255,0.11); box-shadow:0 34px 90px rgba(0,0,0,0.72);">
      <div style="height:38px; background:rgba(255,255,255,0.03); border-bottom:1px solid rgba(255,255,255,0.08); position:relative; display:flex; align-items:center; justify-content:center;">
        <div style="position:absolute; left:16px; display:flex; gap:8px;">
          <span style="width:11px; height:11px; border-radius:6px; background:#ff5f57;"></span>
          <span style="width:11px; height:11px; border-radius:6px; background:#febc2e;"></span>
          <span style="width:11px; height:11px; border-radius:6px; background:#28c840;"></span>
        </div>
        <span class="mono" style="font-size:13px; color:#6c7079;">twin cli</span>
      </div>

      <div class="mono" style="padding:26px 32px 28px; font-size:17px; line-height:1.72;">
        <div><span style="color:#3ddc84;">$</span> twin status --json</div>
        <div style="color:#9fa2aa; padding-left:20px; font-size:15px;">{"android":[{"model":"Pixel 10 Pro","wifi":true,"os":"16"}],"iphone":[{"name":"iPhone","os":"27"}]}</div>

        <div style="margin-top:14px;"><span style="color:#3ddc84;">$</span> twin shot both</div>
        <div style="color:#5ec8f0; padding-left:20px;">~/Downloads/qa/2026-12-03/18.04.12 both.png</div>

        <div style="margin-top:14px;"><span style="color:#3ddc84;">$</span> twin record start both &amp;&amp; sleep 6 &amp;&amp; twin record stop</div>
        <div style="color:#5ec8f0; padding-left:20px;">~/Downloads/qa/2026-12-03/18.04.19 both.mp4</div>

        <div style="margin-top:14px;"><span style="color:#5ec8f0;">$</span> twin iphone ui --json</div>
        <div style="color:#9fa2aa; padding-left:20px; font-size:15.5px;">
          <div>[{ <span style="color:#3ddc84;">"role"</span>: <span style="color:#f2f3f5;">"Header"</span>, <span style="color:#3ddc84;">"label"</span>: <span style="color:#f2f3f5;">"Savings"</span> },</div>
          <div>&nbsp;{ <span style="color:#3ddc84;">"role"</span>: <span style="color:#f2f3f5;">"Button"</span>, <span style="color:#3ddc84;">"label"</span>: <span style="color:#f2f3f5;">"Send"</span>, <span style="color:#3ddc84;">"id"</span>: <span style="color:#f2f3f5;">"send_btn"</span> },</div>
          <div>&nbsp;{ <span style="color:#3ddc84;">"role"</span>: <span style="color:#f2f3f5;">"Button"</span>, <span style="color:#3ddc84;">"label"</span>: <span style="color:#f2f3f5;">"Receive"</span>, <span style="color:#3ddc84;">"id"</span>: <span style="color:#f2f3f5;">"recv_btn"</span> }]</div>
        </div>
      </div>
    </div>

    <div style="position:absolute; left:72px; right:72px; bottom:42px; display:grid; grid-template-columns:repeat(3, 1fr); gap:28px;">
      <div style="border-top:1px solid rgba(255,255,255,0.1); padding-top:14px;">
        <div style="font-size:16px; font-weight:600; color:#f2f3f5;">Drive open mirrors from scripts</div>
        <div style="font-size:14px; color:#9fa2aa; margin-top:4px;">Take screenshots and MP4s via local Unix socket.</div>
      </div>
      <div style="border-top:1px solid rgba(255,255,255,0.1); padding-top:14px;">
        <div style="font-size:16px; font-weight:600; color:#f2f3f5;">Read iPhone accessibility trees</div>
        <div style="font-size:14px; color:#9fa2aa; margin-top:4px;">Walks VoiceOver elements over USB with zero phone apps.</div>
      </div>
      <div style="border-top:1px solid rgba(255,255,255,0.1); padding-top:14px;">
        <div style="font-size:16px; font-weight:600; color:#f2f3f5;">Zero-friction QA and CI</div>
        <div style="font-size:14px; color:#9fa2aa; margin-top:4px;">Works alongside Claude Code, Codex, and shell loops.</div>
      </div>
    </div>
  </div>`)

  // 5. Menu bar popover & detached window mode
  const ph5 = wrapHtml(`
  <div class="canvas">
    <div class="menubar">
      <div class="left">
        <span style="font-weight:700; color:#f2f3f5;">Twin</span>
        <span style="color:#9fa2aa;">Devices</span>
        <span style="color:#9fa2aa;">Capture</span>
        <span style="color:#9fa2aa;">Window</span>
      </div>
      <div class="right">
        <div class="tray">${TWIN_SVG(16)}</div>
        <span>Thu 18:04</span>
      </div>
    </div>

    <div style="position:absolute; left:58px; top:32px; bottom:0; width:304px; display:flex; flex-direction:column; justify-content:center; gap:20px;">
      <h1 style="font-size:44px; font-weight:800; letter-spacing:-0.038em; line-height:1.06;">
        Always one<br><span class="grad">click away.</span>
      </h1>
      <p style="font-size:17px; line-height:1.52; color:#9fa2aa;">
        Launch physical phones side by side, start Android emulators, or control running iOS simulators from your menu bar.
      </p>
      <div style="border-top:1px solid rgba(255,255,255,0.09); padding-top:16px; margin-top:6px;">
        <div style="font-size:16px; font-weight:600; color:#f2f3f5;">Detached window mode</div>
        <div style="font-size:14.5px; color:#9fa2aa; margin-top:4px; line-height:1.45;">
          Pop the tray into a standard macOS window with a sidebar anytime.
        </div>
      </div>
    </div>

    <div style="position:absolute; left:394px; top:86px; width:360px; height:525px; filter:drop-shadow(0 28px 66px rgba(0,0,0,0.72));">
      <img src="${popDevices}" style="width:100%; height:100%; object-fit:contain;">
    </div>

    <div style="position:absolute; right:50px; top:112px; width:446px; display:flex; flex-direction:column; gap:22px;">
      <div style="width:446px; height:311px; border-radius:12px; overflow:hidden; border:1px solid rgba(255,255,255,0.12); box-shadow:0 28px 70px rgba(0,0,0,0.72);">
        <img src="${winDevices}" style="width:100%; height:100%; object-fit:cover;">
      </div>
      <div style="border-top:1px solid rgba(255,255,255,0.09); padding-top:16px;">
        <div style="font-size:16px; font-weight:600; color:#f2f3f5;">Physical and virtual in one list</div>
        <div style="font-size:14.5px; color:#9fa2aa; margin-top:4px; line-height:1.45;">
          Start, stop, or delete Android AVDs and jump straight to running Xcode simulators.
        </div>
      </div>
      <div style="border-top:1px solid rgba(255,255,255,0.09); padding-top:16px;">
        <div style="font-size:16px; font-weight:600; color:#f2f3f5;">Keyboard-first navigation</div>
        <div style="font-size:14.5px; color:#9fa2aa; margin-top:4px; line-height:1.45;">
          Tab between controls, Return to launch, and left or right arrows to switch pages.
        </div>
      </div>
    </div>
  </div>`)

  return [
    ['ph-1-hero.png', ph1],
    ['ph-2-pair.png', ph2],
    ['ph-3-capture.png', ph3],
    ['ph-4-cli.png', ph4],
    ['ph-5-menubar.png', ph5],
  ]
}

async function main() {
  fs.mkdirSync(OUT, { recursive: true })
  const browser = await chromium.launch({ headless: true, executablePath: findChromium() })
  try {
    const context = await browser.newContext({
      viewport: { width: 1270, height: 760 },
      deviceScaleFactor: 2,
    })
    const page = await context.newPage()
    for (const [name, html] of buildSlides()) {
      await page.setContent(html, { waitUntil: 'networkidle' })
      await page.evaluate(() => document.fonts.ready)
      const dest = path.join(OUT, name)
      await page.screenshot({ path: dest, type: 'png' })
      console.log(`  rendered ${name} (2540x1520 @2x)`)
    }
  } finally {
    await browser.close()
  }
}

main().catch((err) => {
  console.error(err)
  process.exit(1)
})
