#!/usr/bin/env node
/**
 * Capture true 2x Retina footage + crisp stills of Twin's interactive Capture bar
 * and Popovers directly from the live Twin landing page widget in headless Chromium.
 */
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'

const ROOT = path.dirname(fileURLToPath(import.meta.url))
const SITE_DIR = process.env.TWIN_SITE_DIR ?? path.resolve(ROOT, '../../website/public/apps/twin')
const OUT_DIR = path.join(ROOT, 'public', 'footage')
const STILLS_DIR = path.join(OUT_DIR, 'stills')

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.png': 'image/png',
  '.webp': 'image/webp',
  '.svg': 'image/svg+xml',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
}

function startServer(dir) {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const clean = (req.url || '/').split('?')[0]
      const rel = clean === '/' ? 'index.html' : clean.replace(/^\/+/, '')
      const full = path.join(dir, rel)
      if (!full.startsWith(dir) || !fs.existsSync(full) || fs.statSync(full).isDirectory()) {
        res.writeHead(404)
        res.end('not found')
        return
      }
      const ext = path.extname(full)
      res.writeHead(200, { 'Content-Type': MIME[ext] || 'application/octet-stream' })
      fs.createReadStream(full).pipe(res)
    })
    server.listen(0, '127.0.0.1', () => {
      resolve({ server, port: server.address().port })
    })
  })
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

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

async function main() {
  fs.mkdirSync(OUT_DIR, { recursive: true })
  fs.mkdirSync(STILLS_DIR, { recursive: true })
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'twin-cap-frames-'))

  const { server, port } = await startServer(SITE_DIR)
  const browser = await chromium.launch({ headless: true, executablePath: findChromium() })

  try {
    const context = await browser.newContext({
      viewport: { width: 1200, height: 1080 },
      deviceScaleFactor: 2,
    })
    const page = await context.newPage()
    await page.goto(`http://127.0.0.1:${port}/`, { waitUntil: 'networkidle' })
    await page.evaluate(() => document.fonts.ready)

    // Isolate #capture-demo cleanly onto a dedicated #0b0c0e stage with generous padding (zero clipping).
    await page.evaluate(() => {
      const demo = document.querySelector('#capture-demo')
      if (!demo) throw new Error('#capture-demo missing')
      // Interrupt the page's auto-demo script by dispatching pointerdown on #capture-demo
      demo.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }))
      document.documentElement.style.background = '#0b0c0e'
      document.body.style.background = '#0b0c0e'
      document.body.style.margin = '0'
      document.body.style.padding = '0'
      document.body.style.overflow = 'hidden'
      // Hide every sibling along the entire ancestor chain up to body so #capture-demo sits at top=0
      let node = demo
      while (node && node !== document.body) {
        const parent = node.parentElement
        if (parent) {
          for (const ch of Array.from(parent.children)) {
            if (ch !== node) ch.style.display = 'none'
          }
          parent.style.margin = '0'
          parent.style.padding = '0'
          parent.style.width = '100%'
          parent.style.maxWidth = 'none'
        }
        node = parent
      }
      const sec = demo.closest('section')
      if (sec) {
        sec.style.display = 'flex'
        sec.style.justifyContent = 'center'
        sec.style.alignItems = 'flex-start'
        sec.style.padding = '28px 0 0'
      }
      demo.classList.add('in')
      demo.style.opacity = '1'
      demo.style.transform = 'none'
      demo.style.transition = 'none'
      const cur = demo.querySelector('.cursor')
      if (cur) {
        cur.style.transition = 'transform 0.34s cubic-bezier(0.22, 1, 0.36, 1), opacity 0.2s ease'
        cur.style.opacity = '1'
        cur.style.zIndex = '60'
      }
      window.scrollTo(0, 0)
    })

    // Ensure images inside #capture-demo are decoded
    await page.evaluate(async () => {
      const imgs = Array.from(document.querySelectorAll('#capture-demo img'))
      await Promise.all(imgs.map((img) => img.decode().catch(() => {})))
    })
    await sleep(300)

    // Measure exact clip bounds around #capture-demo (720x880 CSS -> 1440x1760 @2x)
    const clip = await page.evaluate(() => {
      const demo = document.querySelector('#capture-demo')
      const r = demo.getBoundingClientRect()
      const w = 720
      const h = 880
      const x = Math.round(r.left + r.width / 2 - w / 2)
      const y = Math.round(Math.max(0, r.top - 16))
      return { x, y, width: w, height: h, scale: 2 }
    })
    console.log('Capture clip (CSS px, 2x Retina output):', clip)

    // Helper to glide the glass cursor to an element's center (or offset) and click it
    const moveCursor = async (selector, dx = 0, dy = 0, ms = 360) => {
      await page.evaluate(
        ({ selector, dx, dy, ms }) => {
          const demo = document.querySelector('#capture-demo')
          const cur = demo.querySelector('.cursor')
          const el = demo.querySelector(selector)
          if (!el || !cur) return
          const dr = demo.getBoundingClientRect()
          const r = el.getBoundingClientRect()
          const cx = r.left - dr.left + r.width / 2 + dx
          const cy = r.top - dr.top + r.height / 2 + dy
          cur.style.transition = `transform ${ms}ms cubic-bezier(0.22, 1, 0.36, 1), opacity 0.2s ease`
          cur.style.opacity = '1'
          cur.style.transform = `translate(${cx - 6}px, ${cy - 6}px)`
        },
        { selector, dx, dy, ms },
      )
      await sleep(ms + 40)
    }

    const clickEl = async (selector, dx = 0, dy = 0) => {
      await moveCursor(selector, dx, dy, 340)
      const box = await page.locator(`#capture-demo ${selector}`).boundingBox()
      if (!box) throw new Error(`Missing ${selector}`)
      await page.mouse.click(box.x + box.width / 2 + dx, box.y + box.height / 2 + dy)
    }

    const hideCursor = async () => {
      await page.evaluate(() => {
        const cur = document.querySelector('#capture-demo .cursor')
        if (cur) cur.style.opacity = '0'
      })
    }

    // Start real-time CDP screenshot loop (~28-30 fps) with exact timestamps
    const cdp = await context.newCDPSession(page)
    let recording = true
    const frames = []
    const t0 = performance.now()

    const captureLoop = (async () => {
      let idx = 0
      while (recording) {
        try {
          const ts = (performance.now() - t0) / 1000
          const { data } = await cdp.send('Page.captureScreenshot', {
            format: 'jpeg',
            quality: 96,
            clip,
            captureBeyondViewport: true,
          })
          const fname = path.join(tmpDir, `${String(idx).padStart(5, '0')}.jpg`)
          fs.writeFileSync(fname, Buffer.from(data, 'base64'))
          frames.push({ file: fname, ts })
          idx++
          const elapsed = (performance.now() - t0) / 1000 - ts
          const wait = Math.max(2, 33 - elapsed * 1000)
          await sleep(wait)
        } catch {
          break
        }
      }
    })()

    const snapStill = async (name) => {
      await hideCursor()
      await sleep(160)
      const { data } = await cdp.send('Page.captureScreenshot', {
        format: 'png',
        clip,
        captureBeyondViewport: true,
      })
      fs.writeFileSync(path.join(STILLS_DIR, name), Buffer.from(data, 'base64'))
      console.log(`  still ${name}`)
    }

    // --- Choreography (~22 seconds total) ---
    // Mark 0: Initial idle state with Both selected
    await sleep(900)
    // Switch target: Android -> iPhone -> Both (shows concentric animated blue ring & sliding pill)
    await clickEl('[data-cap="target-android"]')
    await sleep(850)
    await clickEl('[data-cap="target-iphone"]')
    await sleep(850)
    await clickEl('[data-cap="target-both"]')
    await sleep(900)

    // Take a screenshot (Shot ⌘S -> flash + saved thumbnail toast)
    await clickEl('[data-cap="shot"]')
    await sleep(1900)

    // Start recording (Record ⌘R -> red outer ring + live timer + touch dots on both phones)
    await clickEl('[data-cap="rec"]')
    await sleep(600)
    await clickEl('[data-phone="android"]', -10, 40)
    await sleep(700)
    await clickEl('[data-phone="iphone"]', 18, -30)
    await sleep(700)
    await clickEl('[data-phone="iphone"]', -24, 95)
    await sleep(650)
    await clickEl('[data-phone="android"]', 22, -45)
    await sleep(550)

    // Stop recording -> saved toast drops below bar
    await clickEl('[data-cap="stop"]')
    await sleep(1500)

    // Click Trim -> inline trim scrubber opens!
    await clickEl('[data-toast-act="trim"]')
    await sleep(1500)
    await clickEl('[data-toast-act="trim-save"]')
    await sleep(1100)

    // Open Captures popover (Recent captures with Show, Copy, Trim, Show All in Finder)
    await clickEl('[data-cap="captures"]')
    await sleep(2300)

    // Open Settings popover (Capture settings: Show touches, Window frame, 60/30 fps, Save to)
    await clickEl('[data-cap="settings"]')
    await sleep(2500)

    // Close settings back to clean idle
    await clickEl('[data-cap="settings"]')
    await hideCursor()
    await sleep(700)

    // Stop capture loop
    recording = false
    await captureLoop
    console.log(`Captured ${frames.length} frames over ${frames.at(-1).ts.toFixed(2)}s`)

    // Write ffmpeg concat demuxer file using exact frame durations so timing is 100% real-time!
    const listPath = path.join(tmpDir, 'frames.txt')
    const lines = []
    for (let i = 0; i < frames.length; i++) {
      const dur = i + 1 < frames.length ? Math.max(0.015, frames[i + 1].ts - frames[i].ts) : 0.033
      lines.push(`file '${frames[i].file}'`)
      lines.push(`duration ${dur.toFixed(4)}`)
    }
    lines.push(`file '${frames.at(-1).file}'`)
    fs.writeFileSync(listPath, lines.join('\n') + '\n')

    const outMp4 = path.join(OUT_DIR, '04-capture.mp4')
    execFileSync(
      'ffmpeg',
      [
        '-y',
        '-f',
        'concat',
        '-safe',
        '0',
        '-i',
        listPath,
        '-vf',
        'fps=30,scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p',
        '-c:v',
        'libx264',
        '-preset',
        'slow',
        '-crf',
        '14',
        '-pix_fmt',
        'yuv420p',
        '-movflags',
        '+faststart',
        outMp4,
      ],
      { stdio: 'pipe' },
    )
    const probe = execFileSync(
      'ffprobe',
      ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=width,height,duration', '-of', 'csv=p=0', outMp4],
      { encoding: 'utf8' },
    ).trim()
    console.log(`  encoded 04-capture.mp4: ${probe}`)

    // Now snap crisp clean stills (cursor hidden) for the Product Hunt gallery!
    // 1. Recording state with red ring + touch dot
    await page.locator('#capture-demo [data-cap="rec"]').click()
    await sleep(1400)
    const ipBox = await page.locator('#capture-demo [data-phone="iphone"]').boundingBox()
    await page.mouse.click(ipBox.x + ipBox.width * 0.52, ipBox.y + ipBox.height * 0.48)
    await sleep(120)
    await snapStill('capture-recording.png')
    await page.locator('#capture-demo [data-cap="stop"]').click()
    await sleep(600)
    await snapStill('capture-toast.png')

    // 2. Recent captures glass popover
    await page.locator('#capture-demo [data-cap="captures"]').click()
    await sleep(400)
    await snapStill('capture-recent.png')

    // 3. Capture settings glass popover
    await page.locator('#capture-demo [data-cap="settings"]').click()
    await sleep(400)
    await snapStill('capture-settings.png')
  } finally {
    await browser.close()
    server.close()
    fs.rmSync(tmpDir, { recursive: true, force: true })
  }
}

main().catch((err) => {
  console.error(err)
  process.exit(1)
})
