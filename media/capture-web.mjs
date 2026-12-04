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

const STILLS_ONLY = process.argv.includes('--stills-only')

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
      // Strip ALL backgrounds, shaders, and wide blurry shadows so 04-capture.webm has true alpha=0 transparency.
      const style = document.createElement('style')
      style.textContent = `
        html, body, main, section, #capture, #capture-demo, .cap-host, .cap-stage, .cap-phones {
          background: transparent !important;
          background-image: none !important;
          box-shadow: none !important;
        }
        #shader, body::before, body::after, main::before, main::after, section::before, section::after {
          display: none !important;
        }
        #capture-demo .cap-bar { box-shadow: inset 0 1px 0 rgba(255, 255, 255, 0.1) !important; }
        #capture-demo .cap-pop,
        #capture-demo .cap-toast,
        #capture-demo .cap-phone,
        #capture-demo .cap-phone img { box-shadow: none !important; filter: none !important; }
      `
      document.head.appendChild(style)
      window.scrollTo(0, 0)
    })

    // Ensure images inside #capture-demo are decoded
    await page.evaluate(async () => {
      const imgs = Array.from(document.querySelectorAll('#capture-demo img'))
      await Promise.all(imgs.map((img) => img.decode().catch(() => {})))
    })
    await sleep(300)

    // Temporarily open a recording + toast + expanded Trim panel to measure full unclipped bounds.
    await page.locator('#capture-demo [data-cap="rec"]').click()
    await sleep(350)
    await page.locator('#capture-demo [data-cap="stop"]').click()
    await sleep(350)
    await page.locator('#capture-demo [data-toast-act="trim"]').click()
    await sleep(350)

    const clip = await page.evaluate(() => {
      const stage = document.querySelector('#capture-demo .cap-stage')
      const ring = stage.querySelector('.cap-ring').getBoundingClientRect()
      const bar = stage.querySelector('.cap-bar').getBoundingClientRect()
      const toast = stage.querySelector('.cap-toast').getBoundingClientRect()
      const left = Math.floor(Math.min(ring.left, bar.left, toast.left) - 10)
      const right = Math.ceil(Math.max(ring.right, bar.right, toast.right) + 10)
      const top = Math.floor(ring.top - 10)
      const bottom = Math.ceil(Math.max(bar.bottom, toast.bottom) + 18)
      return { x: left, y: top, width: right - left, height: bottom - top, scale: 2 }
    })
    console.log('Capture clip with expanded Trim headroom (CSS px, 2x Retina alpha):', clip)

    // Reset #capture-demo cleanly by reloading the page so state starts fresh with zero open toast/captures.
    await page.reload({ waitUntil: 'networkidle' })
    await page.evaluate(() => document.fonts.ready)
    await page.evaluate(() => {
      const demo = document.querySelector('#capture-demo')
      demo.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }))
      document.documentElement.style.background = 'transparent'
      document.body.style.background = 'transparent'
      document.body.style.margin = '0'
      document.body.style.padding = '0'
      document.body.style.overflow = 'hidden'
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
        cur.style.transition = 'transform 0.68s cubic-bezier(0.22, 1, 0.36, 1), opacity 0.3s ease'
        cur.style.opacity = '1'
        cur.style.zIndex = '60'
      }
      const style = document.createElement('style')
      style.textContent = `
        html, body, main, section, #capture, #capture-demo, .cap-host, .cap-stage, .cap-phones {
          background: transparent !important;
          background-image: none !important;
          box-shadow: none !important;
        }
        #shader, body::before, body::after, main::before, main::after, section::before, section::after {
          display: none !important;
        }
        #capture-demo .cap-bar { box-shadow: inset 0 1px 0 rgba(255, 255, 255, 0.1) !important; }
        #capture-demo .cap-pop,
        #capture-demo .cap-toast,
        #capture-demo .cap-phone,
        #capture-demo .cap-phone img { box-shadow: none !important; filter: none !important; }
      `
      document.head.appendChild(style)
      window.scrollTo(0, 0)
    })
    await page.evaluate(async () => {
      const imgs = Array.from(document.querySelectorAll('#capture-demo img'))
      await Promise.all(imgs.map((img) => img.decode().catch(() => {})))
    })
    await sleep(300)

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

    // Use true alpha transparency from the start so 04-capture.webm and all stills float as clean silhouettes.
    const cdp = await context.newCDPSession(page)
    await page.evaluate(() => {
      document.documentElement.style.background = 'transparent'
      document.body.style.background = 'transparent'
    })
    await cdp.send('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } })

    const snapStill = async (name, customClip) => {
      await hideCursor()
      await sleep(160)
      const { data } = await cdp.send('Page.captureScreenshot', {
        format: 'png',
        clip: customClip ?? clip,
        captureBeyondViewport: true,
      })
      fs.writeFileSync(path.join(STILLS_DIR, name), Buffer.from(data, 'base64'))
      console.log(`  still ${name} (${(customClip ?? clip).width}x${(customClip ?? clip).height} @2x)`)
    }

    if (!STILLS_ONLY) {
      let recording = true
      const frames = []
      const t0 = performance.now()

      const captureLoop = (async () => {
        let idx = 0
        while (recording) {
          try {
            const ts = (performance.now() - t0) / 1000
            const { data } = await cdp.send('Page.captureScreenshot', {
              format: 'png',
              clip,
              captureBeyondViewport: true,
            })
            const fname = path.join(tmpDir, `${String(idx).padStart(5, '0')}.png`)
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

      // Slow choreography by 2x during PNG frame capture and re-time back by 2x in ffmpeg for buttery smooth 30 fps!
      const SLOW = 2.0
      const moveSlow = (sel, dx = 0, dy = 0) => moveCursor(sel, dx, dy, Math.round(340 * SLOW))
      const clickSlow = async (sel, dx = 0, dy = 0) => {
        await moveSlow(sel, dx, dy)
        const box = await page.locator(`#capture-demo ${sel}`).boundingBox()
        if (!box) throw new Error(`Missing ${sel}`)
        await page.mouse.click(box.x + box.width / 2 + dx, box.y + box.height / 2 + dy)
      }
      const wait = (ms) => sleep(Math.round(ms * SLOW))

      // --- Choreography (~22 seconds final duration after 2x speed-up) ---
      await wait(700)
      await clickSlow('[data-cap="target-android"]')
      await wait(700)
      await clickSlow('[data-cap="target-iphone"]')
      await wait(700)
      await clickSlow('[data-cap="target-both"]')
      await wait(750)

      await clickSlow('[data-cap="shot"]')
      await wait(1600)

      await clickSlow('[data-cap="rec"]')
      await wait(550)
      await clickSlow('[data-phone="android"]', -10, 40)
      await wait(650)
      await clickSlow('[data-phone="iphone"]', 18, -30)
      await wait(650)
      await clickSlow('[data-phone="iphone"]', -24, 95)
      await wait(600)
      await clickSlow('[data-phone="android"]', 22, -45)
      await wait(500)

      await clickSlow('[data-cap="stop"]')
      await wait(1300)

      await clickSlow('[data-toast-act="trim"]')
      await wait(1500)
      await clickSlow('[data-toast-act="trim-save"]')
      await wait(1000)

      await clickSlow('[data-cap="captures"]')
      await wait(2000)

      await clickSlow('[data-cap="settings"]')
      await wait(2200)

      await clickSlow('[data-cap="settings"]')
      await hideCursor()
      await wait(600)

      recording = false
      await captureLoop
      console.log(`Captured ${frames.length} RGBA PNG frames over ${frames.at(-1).ts.toFixed(2)}s (2x slowed)`)

      const listPath = path.join(tmpDir, 'frames.txt')
      const lines = []
      for (let i = 0; i < frames.length; i++) {
        const rawDur = i + 1 < frames.length ? Math.max(0.015, frames[i + 1].ts - frames[i].ts) : 0.033
        const dur = rawDur / SLOW
        lines.push(`file '${frames[i].file}'`)
        lines.push(`duration ${dur.toFixed(5)}`)
      }
      lines.push(`file '${frames.at(-1).file}'`)
      fs.writeFileSync(listPath, lines.join('\n') + '\n')

      const outWebm = path.join(OUT_DIR, '04-capture.webm')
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
          // Clamp any stray residual low alpha (<=12) strictly to 0 so there is NEVER a faint rectangular matte!
          "fps=30,scale=trunc(iw/2)*2:trunc(ih/2)*2:out_color_matrix=bt709,format=rgba,lut=a='if(lte(val,12),0,val)',format=yuva420p",
          '-c:v',
          'libvpx-vp9',
          '-pix_fmt',
          'yuva420p',
          '-lossless',
          '1',
          '-colorspace',
          'bt709',
          '-color_primaries',
          'bt709',
          '-color_trc',
          'bt709',
          '-deadline',
          'good',
          '-cpu-used',
          '4',
          '-row-mt',
          '1',
          '-auto-alt-ref',
          '0',
          outWebm,
        ],
        { stdio: 'pipe' },
      )
      const probe = execFileSync(
        'ffprobe',
        ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=width,height,pix_fmt,duration', '-of', 'csv=p=0', outWebm],
        { encoding: 'utf8' },
      ).trim()
      console.log(`  encoded 04-capture.webm: ${probe}`)
    }

    // Trigger recording + stop once to snap clean alpha-transparent stills for social slides
    await page.locator('#capture-demo [data-cap="shot"]').click()
    await sleep(300)
    await page.locator('#capture-demo [data-cap="rec"]').click()
    await sleep(1300)
    const ipBox = await page.locator('#capture-demo [data-phone="iphone"]').boundingBox()
    await page.mouse.click(ipBox.x + ipBox.width * 0.52, ipBox.y + ipBox.height * 0.48)
    await sleep(120)

    await snapStill('capture-recording.png', clip)
    await page.locator('#capture-demo [data-cap="stop"]').click()
    await sleep(600)
    await snapStill('capture-toast.png', clip)

    await page.locator('#capture-demo [data-cap="captures"]').click()
    await sleep(400)
    await snapStill('capture-recent.png', clip)

    await page.locator('#capture-demo [data-cap="settings"]').click()
    await sleep(400)
    await snapStill('capture-settings.png', clip)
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
