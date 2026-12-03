import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { Config } from '@remotion/cli/config'

// Remotion's own headless shell hangs before the root loads on this macOS; Playwright's works.
const playwright = path.join(os.homedir(), 'Library/Caches/ms-playwright')
const shell = fs.existsSync(playwright)
  ? fs
      .readdirSync(playwright)
      .filter((d) => d.startsWith('chromium_headless_shell-'))
      .map((d) => path.join(playwright, d, 'chrome-headless-shell-mac-arm64/chrome-headless-shell'))
      .find((p) => fs.existsSync(p))
  : undefined

Config.setBrowserExecutable(process.env.REMOTION_CHROME ?? shell ?? null)
Config.setVideoImageFormat('png')
Config.setCodec('h264')
Config.setPixelFormat('yuv420p')
Config.setColorSpace('bt709')
Config.setCrf(12)
Config.setConcurrency(8)
