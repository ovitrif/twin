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
Config.setScale(1.5) // 2880x1620 Retina QHD+ — preserves 2x Retina footage sharpness cleanly
Config.setVideoImageFormat('png')
Config.setCodec('h264')
Config.setPixelFormat('yuv420p')
Config.setColorSpace('bt709')
Config.setCrf(10)
Config.setX264Preset('slow')
Config.setConcurrency(8)

// Bias x264 toward dark-surface precision (no-dct-decimate=1 prevents dark-grey gradient flattening).
Config.overrideFfmpegCommand(({ type, args }) => {
  if (type !== 'stitcher') return args
  const outIdx = args.length - 1
  return [
    ...args.slice(0, outIdx),
    '-x264-params',
    'aq-mode=3:aq-strength=1.1:deblock=-1,-1:no-dct-decimate=1',
    '-movflags',
    '+faststart',
    args[outIdx],
  ]
})
