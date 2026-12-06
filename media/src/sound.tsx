import React from 'react'
import { Audio, Sequence, interpolate, staticFile } from 'remotion'
import { FPS } from './theme'
import voMeta from './vo.json'

export type Cue = { id: keyof typeof voMeta; at: number; volume?: number }
export type Hit = {
  name: 'ping1' | 'ping2' | 'ping3' | 'ping4' | 'reveal' | 'slide' | 'slide2' | 'tap' | 'shutter' | 'chime'
  at: number
  volume?: number
}

const pad = 6

export const voFrames = (id: keyof typeof voMeta) => Math.ceil(voMeta[id].duration * FPS)

/** Fails render fast if two voice lines would ever overlap or outrun the composition. */
export function checkCues(cues: Cue[], totalFrames: number): Cue[] {
  const sorted = [...cues].sort((a, b) => a.at - b.at)
  for (let i = 0; i < sorted.length; i++) {
    const a = sorted[i]
    const end = a.at + voFrames(a.id)
    if (end > totalFrames - 4) {
      throw new Error(`VO "${a.id}" ends at frame ${end}, past composition end ${totalFrames}`)
    }
    const next = sorted[i + 1]
    if (next && end + 4 > next.at) {
      throw new Error(`VO overlap: "${a.id}" ends at ${end}, "${next.id}" starts at ${next.at}`)
    }
  }
  return sorted
}

export const Voice: React.FC<{ cues: Cue[] }> = ({ cues }) => (
  <>
    {cues.map((q) => (
      <Sequence key={`${q.id}-${q.at}`} from={q.at} durationInFrames={voFrames(q.id) + 12}>
        <Audio src={staticFile(`audio/vo/${q.id}.wav`)} volume={q.volume ?? 0.96} />
      </Sequence>
    ))}
  </>
)

export const Sfx: React.FC<{ hits: Hit[] }> = ({ hits }) => (
  <>
    {hits.map((h, i) => (
      <Sequence key={i} from={Math.max(0, h.at)} durationInFrames={FPS * 2}>
        <Audio src={staticFile(`audio/sfx/${h.name}.wav`)} volume={h.volume ?? 0.5} />
      </Sequence>
    ))}
  </>
)

export const Music: React.FC<{ src: string; cues: Cue[]; base?: number; under?: number; total: number; fadeOut?: number }> = ({
  src,
  cues,
  base = 0.5,
  under = 0.2,
  total,
  fadeOut = 45,
}) => {
  const ranges = cues.map((q) => [q.at - pad, q.at + voFrames(q.id) + pad] as const)
  const vol = (f: number) => {
    let duck = 0
    for (const [s, e] of ranges) {
      if (f >= s - 8 && f <= e + 10) {
        const up = interpolate(f, [s - 8, s], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })
        const dn = interpolate(f, [e, e + 10], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })
        duck = Math.max(duck, Math.min(up, dn))
      }
    }
    const level = base - duck * (base - under)
    const fin = interpolate(f, [0, 18], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })
    const fout = interpolate(f, [total - fadeOut, total], [1, 0], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })
    return level * fin * fout
  }
  return <Audio src={staticFile(src)} volume={vol} />
}
