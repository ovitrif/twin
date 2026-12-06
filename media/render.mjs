import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'

const [, , comp, outArg, ...extra] = process.argv
if (!comp || !outArg) {
  console.error('Usage: node render.mjs <CompositionId> <out.mp4> [--website <out-website.mp4>] [--share <out-share.mp4>] [--frames=a-b]')
  process.exit(1)
}

let websiteOut = null
let shareOut = null
const remotionArgs = []
for (let i = 0; i < extra.length; i++) {
  if (extra[i] === '--website') {
    websiteOut = extra[++i]
  } else if (extra[i] === '--share') {
    shareOut = extra[++i]
  } else {
    remotionArgs.push(extra[i])
  }
}

const outPath = path.resolve(outArg)
const tmpDir = path.resolve('.tmp')
fs.mkdirSync(path.dirname(outPath), { recursive: true })
fs.mkdirSync(tmpDir, { recursive: true })
const master = path.join(tmpDir, `${comp.toLowerCase()}-4k-master.mp4`)

const run = (cmd, args) => {
  execFileSync(cmd, args, { stdio: 'inherit' })
}

try {
  console.log(`\n[1/2] Rendering 4K lossless 4:4:4 master for ${comp}...`)
  run('pnpm', ['exec', 'remotion', 'render', comp, master, ...remotionArgs])

  const vf10 =
    'format=gbrp16le,deband=1thr=0.015:2thr=0.015:3thr=0.015:range=16:blur=1,scale=in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p10le'

  console.log(`\n[2/2] Encoding 4K 10-bit HEVC (hvc1 Main10) -> ${outPath}...`)
  run('ffmpeg', [
    '-y',
    '-loglevel', 'warning',
    '-stats',
    '-i', master,
    '-vf', vf10,
    '-c:v', 'libx265',
    '-preset', 'medium',
    '-crf', '17',
    '-tag:v', 'hvc1',
    '-x265-params', 'log-level=error:aq-mode=3:aq-strength=1.0:sao=0:deblock=-1,-1:colorprim=bt709:transfer=bt709:colormatrix=bt709',
    '-c:a', 'copy',
    '-movflags', '+faststart',
    outPath,
  ])

  if (websiteOut) {
    const websitePath = path.resolve(websiteOut)
    fs.mkdirSync(path.dirname(websitePath), { recursive: true })
    console.log(`\n[bonus] Encoding 4K 10-bit AV1 website cut -> ${websitePath}...`)
    run('ffmpeg', [
      '-y',
      '-loglevel', 'warning',
      '-stats',
      '-i', master,
      '-vf', vf10,
      '-c:v', 'libsvtav1',
      '-preset', '6',
      '-crf', '22',
      '-svtav1-params', 'enable-qm=1:qm-min=0',
      '-colorspace', 'bt709',
      '-color_primaries', 'bt709',
      '-color_trc', 'bt709',
      '-c:a', 'copy',
      '-movflags', '+faststart',
      websitePath,
    ])
  }

  if (shareOut) {
    const sharePath = path.resolve(shareOut)
    fs.mkdirSync(path.dirname(sharePath), { recursive: true })
    console.log(`\n[bonus] Encoding 1080p 8-bit H.264 share cut -> ${sharePath}...`)
    run('ffmpeg', [
      '-y',
      '-loglevel', 'warning',
      '-stats',
      '-i', master,
      '-vf', 'scale=1920:1080:flags=lanczos+accurate_rnd+full_chroma_int,noise=alls=1:allf=t,format=yuv420p',
      '-c:v', 'libx264',
      '-preset', 'slow',
      '-crf', '17',
      '-profile:v', 'high',
      '-level:v', '4.2',
      '-g', '60',
      '-x264-params', 'aq-mode=3:aq-strength=1.0:deblock=-1,-1',
      '-colorspace', 'bt709',
      '-color_primaries', 'bt709',
      '-color_trc', 'bt709',
      '-color_range', 'tv',
      '-c:a', 'aac',
      '-b:a', '192k',
      '-ar', '48000',
      '-ac', '2',
      '-movflags', '+faststart',
      sharePath,
    ])
  }
} finally {
  fs.rmSync(master, { force: true })
}
