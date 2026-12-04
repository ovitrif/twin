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
Config.setScale(4 / 3) // 2560x1440 QHD — crisp Retina playback under Cloudflare's 25 MiB asset limit
Config.setVideoImageFormat('png')
Config.setCodec('h264')
Config.setPixelFormat('yuv420p')
Config.setColorSpace('bt709')
Config.setCrf(16)
Config.setX264Preset('slow')
Config.setConcurrency(8)

// Bias x264 toward clean dark-surface gradients while keeping file size web-friendly.
Config.overrideFfmpegCommand(({ type, args }) => {
  if (type !== 'stitcher') return args
  const outIdx = args.length - 1
  return [
    ...args.slice(0, outIdx),
    '-x264-params',
    'aq-mode=3:aq-strength=0.95:deblock=-1,-1',
    '-movflags',
    '+faststart',
    args[outIdx],
  ]
})
