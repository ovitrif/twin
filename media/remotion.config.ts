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
// Render at true 4K UHD (3840x2160) lossless 4:4:4 intermediate; render.mjs encodes final 10-bit HEVC/AV1 with system ffmpeg.
Config.setScale(2)
Config.setCodec('h264')
Config.setPixelFormat('yuv444p')
Config.setColorSpace('bt709')
Config.setCrf(1)
Config.setX264Preset('ultrafast')
Config.setConcurrency(8)
