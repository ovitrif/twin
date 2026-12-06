import React from 'react'
import { AbsoluteFill, Img, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from 'remotion'
import { AppWindow, Backdrop, type BgVariant, Clip, Glint, Lights, Logo, MacCursor, MacMenuBar, MirrorTitleBar, TouchDot, Typed, Words, ease, fade } from './kit'
import { type Cue, type Hit, Music, Sfx, Voice, checkCues, voFrames } from './sound'
import { FPS, c, mono, sans } from './theme'

type Cap = [number, string, string | undefined, keyof typeof import('./vo.json')]

type VideoShot = {
  kind: 'video'
  src: string
  from: number
  to: number
  rate: number
  size: [number, number]
  scale?: number
  border?: boolean
  menuBar?: boolean
  caps: Cap[]
}

type MirrorShot = {
  kind: 'mirror'
  duration: number
  caps: Cap[]
}

type CliShot = {
  kind: 'cli'
  duration: number
  caps: Cap[]
}

type Shot = VideoShot | MirrorShot | CliShot
type Chapter = { title: string; shots: Shot[] }

const RAW_CHAPTERS: Chapter[] = [
  {
    title: 'Live control',
    shots: [
      {
        kind: 'mirror',
        duration: 19.5,
        caps: [
          [0.3, 'Physical phones at 60+ fps', 'Android and iPhone in one borderless window—even in the EU.', 'walk-mirror-0'],
          [6.5, 'Live touch, typing & ⌘V paste', 'Click, swipe, type from your Mac, and share your clipboard.', 'walk-mirror-1'],
          [13.1, 'Edge resize & auto-rotation', 'Hold ⌘ for the title bar; mirrors turn live with the phone.', 'walk-mirror-2'],
        ],
      },
    ],
  },
  {
    title: 'Capture & trim',
    shots: [
      {
        kind: 'video',
        src: '04-capture',
        from: 0.2,
        to: 21.8,
        rate: 0.9,
        size: [668, 890],
        scale: 0.9,
        border: false,
        caps: [
          [0.3, 'Glass capture bar underneath', 'Target Both, Android, or iPhone with the live selection ring.', 'walk-cap-0'],
          [4.2, 'Zero-permission PNGs (⌘S)', "Encodes Twin's own frames—no Screen Recording prompts.", 'walk-cap-1'],
          [7.4, '60 fps H.264 video (⌘R)', 'Bakes in live touch dots while keeping the red ring out.', 'walk-cap-2'],
          [12.4, 'Trim inline & drag to PRs', 'Cut dead air in the toast or drag straight into PRs & Slack.', 'walk-cap-3'],
          [17.6, 'Recent clips & capture settings', 'Reopen captures, toggle touch dots, or pick 60 and 30 fps.', 'walk-cap-4'],
        ],
      },
    ],
  },
  {
    title: 'CLI & agents',
    shots: [
      {
        kind: 'cli',
        duration: 15.2,
        caps: [
          [0.3, 'Eyes for Claude Code & Codex', 'Run twin shot and twin record over a fast local Unix socket.', 'walk-cli-0'],
          [7.8, 'Live iPhone UI tree over USB', 'twin iphone ui --json dumps structured VoiceOver elements.', 'walk-cli-1'],
        ],
      },
    ],
  },
  {
    title: 'Wi-Fi pairing',
    shots: [
      {
        kind: 'video',
        src: '02-pair',
        from: 0.1,
        to: 8.1,
        rate: 0.78,
        size: [420, 612],
        scale: 1.08,
        border: false,
        caps: [
          [0.2, 'Add Android without cables', 'Open Pair—no manual IP addresses or terminal ports.', 'walk-pair-0'],
          [2.0, 'Scan one QR code', 'Bundled adb handles mDNS discovery, pairing, and connect.', 'walk-pair-1'],
          [5.6, 'Automatic Wi-Fi reconnect', 'Scan once; Twin reconnects whenever your phone is on Wi-Fi.', 'walk-pair-2'],
        ],
      },
    ],
  },
  {
    title: 'Device hub',
    shots: [
      {
        kind: 'video',
        src: '01-popover',
        from: 0.1,
        to: 15.8,
        rate: 1.0,
        size: [420, 612],
        scale: 1.05,
        border: false,
        menuBar: true,
        caps: [
          [0.2, 'Physical & virtual in one hub', 'Wi-Fi Android, USB iPhone, AVDs, and running iOS simulators.', 'walk-pop-0'],
          [5.4, 'One-click side by side', 'Launch both physical phones together or boot AVDs on demand.', 'walk-pop-1'],
          [10.2, 'Live logs & mirror settings', 'Inspect connection events, window size, and agent UI access.', 'walk-pop-2'],
        ],
      },
      {
        kind: 'video',
        src: '03-window',
        from: 0.2,
        to: 11.2,
        rate: 1.25,
        size: [860, 600],
        scale: 1.0,
        border: true,
        caps: [
          [0.3, 'Detach to your Dock', 'Pop out a full sidebar window for long QA sessions.', 'walk-win-0'],
        ],
      },
    ],
  },
]

const CARD = 40
const INTRO = 86
const OUTRO = 152
const LEAD = 0.55

function paceShot(s: Shot): Shot {
  if (s.kind === 'video') {
    const fits = s.caps.map((cap, i) => ((s.caps[i + 1]?.[0] ?? s.to) - cap[0]) / (voFrames(cap[3]) / FPS + LEAD))
    return { ...s, rate: Math.max(0.26, Math.min(s.rate, ...fits)) }
  }
  // Ensure synthetic mirror/cli shots have enough duration for every caption + breathing room
  const last = s.caps.at(-1)!
  const minDur = last[0] + voFrames(last[3]) / FPS + 1.1
  return { ...s, duration: Math.max(s.duration, minDur) }
}

const CHAPTERS: Chapter[] = RAW_CHAPTERS.map((ch) => ({ ...ch, shots: ch.shots.map(paceShot) }))

const shotFrames = (s: Shot) =>
  s.kind === 'video' ? Math.round(((s.to - s.from) / s.rate) * FPS) : Math.round(s.duration * FPS)

const capFrame = (s: Shot, sec: number) =>
  s.kind === 'video' ? Math.round(((sec - s.from) / s.rate) * FPS) : Math.round(sec * FPS)

const timeline = (() => {
  let at = INTRO
  return CHAPTERS.map((ch, i) => {
    const start = at
    at += CARD
    const shots = ch.shots.map((s) => {
      const r = { shot: s, at, dur: shotFrames(s) }
      at += r.dur
      return r
    })
    return { ch, i, start, end: at, shots }
  })
})()

export const WALK_FRAMES = timeline.at(-1)!.end + OUTRO

const CUES: Cue[] = checkCues(
  [
    { id: 'walk-intro', at: 16 },
    ...timeline.flatMap((t) =>
      t.shots.flatMap(({ shot, at }) => shot.caps.map((cap) => ({ id: cap[3], at: at + capFrame(shot, cap[0]) + 4 }))),
    ),
    { id: 'walk-end', at: WALK_FRAMES - OUTRO + 14 },
  ],
  WALK_FRAMES,
)

const HITS: Hit[] = [
  { name: 'chime', at: 10, volume: 0.52 },
  ...timeline.map((t, idx) => ({ name: (idx % 2 === 0 ? 'slide' : 'slide2') as Hit['name'], at: t.start - 2, volume: 0.50 })),
  ...timeline.flatMap((t) =>
    t.shots.flatMap(({ shot, at }) =>
      shot.caps.map((cap) => ({
        name: (cap[3] === 'walk-cap-1' ? 'shutter' : 'tap') as Hit['name'],
        at: at + capFrame(shot, cap[0]),
        volume: cap[3] === 'walk-cap-1' ? 0.54 : 0.32,
      })),
    ),
  ),
  { name: 'reveal', at: WALK_FRAMES - OUTRO + 2, volume: 0.60 },
  { name: 'chime', at: WALK_FRAMES - OUTRO + 12, volume: 0.54 },
]

function activeCaption(shot: Shot, f: number) {
  const t = shot.kind === 'video' ? shot.from + (f / FPS) * shot.rate : f / FPS
  let i = -1
  shot.caps.forEach((cap, k) => {
    if (t >= cap[0]) i = k
  })
  if (i < 0) return null
  const [at, title, sub] = shot.caps[i]
  const local = capFrame(shot, at)
  const nextAt = shot.caps[i + 1]?.[0]
  const end = nextAt === undefined ? shotFrames(shot) : capFrame(shot, nextAt)
  const o = fade(f, local, local + 10) * (1 - fade(f, end - 6, end))
  return { title, sub, o, idx: i }
}

/** Interactive side-by-side live mirror showcase for Chapter 1. */
const MirrorShotView: React.FC<{ shot: MirrorShot; dur: number; chapter: string }> = ({ shot, dur, chapter }) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const s = spring({ frame: f, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, dur - 10, dur)
  const cap = activeCaption(shot, f)

  const rotateT = fade(f, Math.round(13.2 * FPS), Math.round(14.5 * FPS))
  const barVis = fade(f, Math.round(12.8 * FPS), Math.round(13.5 * FPS)) * (1 - fade(f, dur - 24, dur - 10))
  const clipBadge = fade(f, Math.round(8.2 * FPS), Math.round(8.9 * FPS)) * (1 - fade(f, Math.round(11.6 * FPS), Math.round(12.2 * FPS)))

  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <div
        style={{
          position: 'absolute',
          left: 130,
          top: 0,
          bottom: 84,
          width: 720,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 20,
        }}
      >
        <div style={{ fontFamily: sans, fontSize: 19, fontWeight: 700, color: c.green, letterSpacing: '0.02em', textTransform: 'uppercase' }}>{chapter}</div>
        {cap && (
          <div style={{ opacity: cap.o, transform: `translateY(${(1 - cap.o) * 10}px)`, display: 'flex', flexDirection: 'column', gap: 16 }}>
            <div style={{ fontFamily: sans, fontSize: 48, fontWeight: 700, letterSpacing: '-0.03em', lineHeight: 1.08, color: c.text }}>
              {cap.title}
            </div>
            {cap.sub && <div style={{ fontFamily: sans, fontSize: 25, lineHeight: 1.48, color: c.muted }}>{cap.sub}</div>}
          </div>
        )}
      </div>

      <div
        style={{
          position: 'absolute',
          right: 140,
          top: 146,
          width: 780,
          height: 740,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'center',
          opacity: Math.min(1, s * 1.4),
          transform: `translateY(${(1 - s) * 18}px)`,
        }}
      >
        {/* Portrait dual-phone stage with smooth single-bar glide (zero phone jump) */}
        <div style={{ position: 'relative', opacity: 1 - rotateT, transform: `scale(${1 - rotateT * 0.05})` }}>
          <div style={{ display: 'flex', gap: 18, position: 'relative' }}>
            {(() => {
              const glideT = interpolate(f, [Math.round(11.0 * FPS), Math.round(11.6 * FPS)], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
              const barLeft = interpolate(glideT, [0, 1], [0, 328])
              const barWidth = interpolate(glideT, [0, 1], [310, 319])
              const barTitle = glideT < 0.5 ? 'Pixel 10 Pro' : 'iPhone'
              const curX = interpolate(glideT, [0, 1], [155, 480])
              return (
                <>
                  <MirrorTitleBar left={barLeft} width={barWidth} title={barTitle} opacity={barVis} yOffset={(1 - barVis) * 6} />
                  <div style={{ position: 'relative', width: 310, height: 692 }}>
                    <div style={{ position: 'relative', width: 310, height: 692, borderRadius: 42, overflow: 'hidden', boxShadow: '0 0 0 1px rgba(255,255,255,0.15)' }}>
                      <Img src={staticFile('assets/hero-android.webp')} style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
                      <TouchDot x={155} y={440} at={215} />
                      <TouchDot x={190} y={510} at={275} />
                    </div>
                  </div>
                  <div style={{ position: 'relative', width: 319, height: 692 }}>
                    <div style={{ position: 'relative', width: 319, height: 692, borderRadius: 44, overflow: 'hidden', boxShadow: '0 0 0 1px rgba(255,255,255,0.15)' }}>
                      <Img src={staticFile('assets/hero-iphone.webp')} style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
                      <TouchDot x={160} y={380} at={240} />
                      <TouchDot x={150} y={495} at={305} />
                    </div>
                  </div>
                  <MacCursor x={curX} y={190} opacity={barVis} />
                </>
              )
            })()}
          </div>

          {/* Shared clipboard toast indicator */}
          <div
            style={{
              position: 'absolute',
              bottom: -20,
              left: '50%',
              transform: `translateX(-50%) translateY(${(1 - clipBadge) * 10}px)`,
              opacity: clipBadge,
              padding: '9px 18px',
              borderRadius: 12,
              background: c.surface,
              border: '1px solid rgba(61,220,132,0.35)',
              fontFamily: sans,
              fontSize: 15,
              fontWeight: 500,
              color: c.text,
              display: 'flex',
              alignItems: 'center',
              gap: 10,
              whiteSpace: 'nowrap',
            }}
          >
            <span style={{ color: c.green, fontFamily: mono, fontWeight: 600 }}>⌘V</span>
            <span>Pasted from Mac clipboard</span>
          </div>
        </div>

        {/* Landscape rotation crossfade */}
        <div
          style={{
            position: 'absolute',
            inset: 0,
            display: 'flex',
            flexDirection: 'column',
            alignItems: 'center',
            justifyContent: 'center',
            gap: 20,
            opacity: rotateT,
            transform: `scale(${0.94 + rotateT * 0.06})`,
          }}
        >
          <div
            style={{
              width: 740,
              height: 332,
              borderRadius: 34,
              overflow: 'hidden',
              boxShadow: '0 0 0 1px rgba(255,255,255,0.16)',
            }}
          >
            <Img src={staticFile('assets/mirror-landscape.webp')} style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
          </div>
          <div style={{ fontFamily: sans, fontSize: 18, color: c.muted }}>
            Rotates live with your phone and locks aspect on resize
          </div>
        </div>
      </div>
    </AbsoluteFill>
  )
}

/** Razor-sharp CLI terminal showcase for Chapter 3. */
const CliShotView: React.FC<{ shot: CliShot; dur: number; chapter: string }> = ({ shot, dur }) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const s = spring({ frame: f, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, dur - 10, dur)
  const cap = activeCaption(shot, f)

  const phase2 = Math.round(7.8 * FPS)

  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <div
        style={{
          position: 'absolute',
          left: (1920 - 1180) / 2,
          top: 108,
          width: 1180,
          borderRadius: 16,
          overflow: 'hidden',
          background: c.surface,
          border: '1px solid rgba(255,255,255,0.09)',
          boxShadow: 'inset 0 1px 0 rgba(225,230,245,0.18)',
          opacity: Math.min(1, s * 1.4),
          transform: `translateY(${(1 - s) * 18}px)`,
        }}
      >
        <div
          style={{
            height: 42,
            background: 'rgba(0,0,0,0.22)',
            borderBottom: '1px solid rgba(255,255,255,0.08)',
            position: 'relative',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            fontFamily: mono,
            fontSize: 14,
            color: c.dim,
          }}
        >
          <Lights cy={21} />
          <span>twin cli</span>
        </div>

        <div
          style={{
            padding: '32px 38px 38px',
            fontFamily: mono,
            fontSize: 21,
            lineHeight: 1.72,
            display: 'flex',
            flexDirection: 'column',
            gap: 10,
            minHeight: 540,
          }}
        >
          <div style={{ display: 'flex', gap: 14 }}>
            <span style={{ color: c.green }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text="twin shot both" at={14} dur={22} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.cyan, opacity: fade(f, 40, 48) }}>
            ~/Downloads/qa/2026-12-06/18.04.12 both.png
          </div>

          <div style={{ height: 8 }} />

          <div style={{ display: 'flex', gap: 14, opacity: fade(f, 64, 72) }}>
            <span style={{ color: c.green }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text="twin record start both" at={70} dur={28} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.muted, opacity: fade(f, 102, 110) }}>
            recording both phones at 60 fps
          </div>

          <div style={{ display: 'flex', gap: 14, opacity: fade(f, 130, 138) }}>
            <span style={{ color: c.green }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text="twin record stop" at={136} dur={22} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.cyan, opacity: fade(f, 164, 172) }}>
            ~/Downloads/qa/2026-12-06/18.04.22 both.mp4
          </div>

          <div style={{ height: 14 }} />

          <div style={{ display: 'flex', gap: 14, opacity: fade(f, phase2, phase2 + 8) }}>
            <span style={{ color: c.cyan }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text="twin iphone ui --json" at={phase2 + 6} dur={28} color={c.cyan} />
            </span>
          </div>
          <div
            style={{
              paddingLeft: 26,
              color: c.muted,
              opacity: fade(f, phase2 + 40, phase2 + 52),
              fontSize: 17.5,
              lineHeight: 1.6,
              display: 'flex',
              flexDirection: 'column',
              gap: 2,
            }}
          >
            <span>{'['}</span>
            <span style={{ paddingLeft: 20 }}>
              {'{ '}
              <span style={{ color: c.green }}>&quot;index&quot;</span>: <span style={{ color: c.text }}>0</span>,{' '}
              <span style={{ color: c.green }}>&quot;label&quot;</span>: <span style={{ color: c.text }}>&quot;Savings&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;traits&quot;</span>: <span style={{ color: c.text }}>&quot;Header&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;caption&quot;</span>: <span style={{ color: c.text }}>&quot;Savings, Heading&quot;</span>
              {' },'}
            </span>
            <span style={{ paddingLeft: 20 }}>
              {'{ '}
              <span style={{ color: c.green }}>&quot;index&quot;</span>: <span style={{ color: c.text }}>1</span>,{' '}
              <span style={{ color: c.green }}>&quot;label&quot;</span>: <span style={{ color: c.text }}>&quot;Send&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;traits&quot;</span>: <span style={{ color: c.text }}>&quot;Button&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;identifier&quot;</span>: <span style={{ color: c.text }}>&quot;send_btn&quot;</span>
              {' },'}
            </span>
            <span style={{ paddingLeft: 20 }}>
              {'{ '}
              <span style={{ color: c.green }}>&quot;index&quot;</span>: <span style={{ color: c.text }}>2</span>,{' '}
              <span style={{ color: c.green }}>&quot;label&quot;</span>: <span style={{ color: c.text }}>&quot;Receive&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;traits&quot;</span>: <span style={{ color: c.text }}>&quot;Button&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;identifier&quot;</span>: <span style={{ color: c.text }}>&quot;recv_btn&quot;</span>
              {' }'}
            </span>
            <span>{']'}</span>
          </div>
        </div>
      </div>

      {cap && (
        <div
          style={{
            position: 'absolute',
            left: (1920 - 1180) / 2,
            right: (1920 - 1180) / 2,
            top: 760,
            display: 'flex',
            flexDirection: 'column',
            gap: 10,
            opacity: cap.o,
            transform: `translateY(${(1 - cap.o) * 8}px)`,
          }}
        >
          <div style={{ fontFamily: sans, fontSize: 32, fontWeight: 700, letterSpacing: '-0.025em', color: c.text }}>
            {cap.title}
          </div>
          {cap.sub && <div style={{ fontFamily: sans, fontSize: 22, color: c.muted }}>{cap.sub}</div>}
        </div>
      )}
    </AbsoluteFill>
  )
}

const VideoShotView: React.FC<{ shot: VideoShot; dur: number; chapter: string }> = ({ shot, dur, chapter }) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const s = spring({ frame: f, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, dur - 10, dur)
  const cap = activeCaption(shot, f)

  const [sw, sh] = shot.size
  const k = shot.scale ?? 1.0
  const w = Math.round(sw * k)
  const h = Math.round(sh * k)

  // Two-column layout for portrait/tall UI (popover, pair, capture); centered top layout for wide window
  const isWide = sw >= 800
  if (!isWide) {
    const rightMargin = sw < 500 ? 220 : 120
    const trayX = 1920 - rightMargin - w / 2
    return (
      <AbsoluteFill style={{ opacity: 1 - out }}>
        {shot.menuBar && <MacMenuBar trayX={trayX} />}

        <div
          style={{
            position: 'absolute',
            left: 130,
            top: shot.menuBar ? 36 : 0,
            bottom: 84,
            width: 780,
            display: 'flex',
            flexDirection: 'column',
            justifyContent: 'center',
            gap: 22,
          }}
        >
          <div style={{ fontFamily: sans, fontSize: 19, fontWeight: 700, color: c.green, letterSpacing: '0.02em', textTransform: 'uppercase' }}>{chapter}</div>
          {cap && (
            <div style={{ opacity: cap.o, transform: `translateY(${(1 - cap.o) * 10}px)`, display: 'flex', flexDirection: 'column', gap: 16 }}>
              <div style={{ fontFamily: sans, fontSize: 52, fontWeight: 800, letterSpacing: '-0.035em', lineHeight: 1.06, color: c.text }}>
                {cap.title}
              </div>
              {cap.sub && <div style={{ fontFamily: sans, fontSize: 25, lineHeight: 1.46, color: c.muted }}>{cap.sub}</div>}
            </div>
          )}
        </div>

        <div
          style={{
            position: 'absolute',
            right: rightMargin,
            top: Math.round((1080 - 76 - h) / 2 + (shot.menuBar ? 20 : 0)),
            opacity: Math.min(1, s * 1.4),
            transform: `translateY(${(1 - s) * 18}px)`,
          }}
        >
          {shot.border ? (
            <AppWindow width={w} height={h} radius={18} border>
              <Clip src={shot.src} from={shot.from} rate={shot.rate} width={w} height={h} />
            </AppWindow>
          ) : (
            <Clip src={shot.src} from={shot.from} rate={shot.rate} width={w} height={h} />
          )}
        </div>
      </AbsoluteFill>
    )
  }

  // Wide detached macOS window (860x600 -> 960x670 centered cleanly above caption)
  const ww = 960
  const wh = 670
  const left = (1920 - ww) / 2
  const top = 92
  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <div
        style={{
          position: 'absolute',
          left,
          top,
          opacity: Math.min(1, s * 1.4),
          transform: `translateY(${(1 - s) * 16}px) scale(${0.985 + s * 0.015})`,
        }}
      >
        <AppWindow width={ww} height={wh} radius={15} border={shot.border ?? true}>
          <Clip src={shot.src} from={shot.from} rate={shot.rate} width={ww} height={wh} />
        </AppWindow>
      </div>

      {cap && (
        <div
          style={{
            position: 'absolute',
            left,
            right: left,
            top: top + wh + 32,
            display: 'flex',
            alignItems: 'baseline',
            justifyContent: 'space-between',
            gap: 32,
            opacity: cap.o,
            transform: `translateY(${(1 - cap.o) * 8}px)`,
          }}
        >
          <div style={{ fontFamily: sans, fontSize: 32, fontWeight: 700, letterSpacing: '-0.025em', color: c.text, whiteSpace: 'nowrap' }}>
            {cap.title}
          </div>
          {cap.sub && <div style={{ fontFamily: sans, fontSize: 21, color: c.muted, textAlign: 'right' }}>{cap.sub}</div>}
        </div>
      )}
    </AbsoluteFill>
  )
}

const ChapterCard: React.FC<{ n: number; total: number; title: string }> = ({ n, total, title }) => {
  const f = useCurrentFrame()
  const out = fade(f, CARD - 10, CARD)
  const enter = fade(f, 0, 12)
  const lineW = interpolate(f, [6, 22], [0, 72], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })
  return (
    <AbsoluteFill
      style={{
        alignItems: 'center',
        justifyContent: 'center',
        gap: 20,
        opacity: (1 - out) * enter,
        transform: `translateY(${(1 - enter) * 10 - out * 8}px)`,
        flexDirection: 'column',
      }}
    >
      <div style={{ fontFamily: sans, fontSize: 22, fontWeight: 500, color: c.muted }}>
        Part {n + 1} of {total}
      </div>
      <Words text={title} size={86} weight={700} align="center" at={3} stagger={3} tracking={-0.035} gradient />
      <div
        style={{
          width: lineW,
          height: 3,
          borderRadius: 2,
          background: `linear-gradient(90deg, ${c.green}, ${c.cyan})`,
          marginTop: 6,
        }}
      />
    </AbsoluteFill>
  )
}

const Chrome: React.FC = () => {
  const f = useCurrentFrame()
  const cur = timeline.findLast((t) => f >= t.start)
  const activeShot = cur?.shots.find((s) => f >= s.at && f < s.at + s.dur)
  const hideTop = activeShot?.shot.kind === 'video' && !!activeShot.shot.menuBar
  const vis = fade(f, INTRO - 10, INTRO) * (1 - fade(f, WALK_FRAMES - OUTRO, WALK_FRAMES - OUTRO + 12))
  return (
    <AbsoluteFill style={{ opacity: vis, pointerEvents: 'none' }}>
      {!hideTop && (
        <div
          style={{
            position: 'absolute',
            left: 56,
            top: 24,
            display: 'flex',
            alignItems: 'center',
            gap: 12,
            fontFamily: sans,
            fontSize: 20,
            fontWeight: 600,
            color: c.text,
          }}
        >
          <Logo size={24} plate={false} />
          <span>Twin</span>
          <span style={{ color: c.dim, fontWeight: 400 }}>/</span>
          <span style={{ color: c.muted, fontWeight: 500 }}>{cur?.ch.title}</span>
        </div>
      )}
      <div style={{ position: 'absolute', left: 56, right: 56, bottom: 24, display: 'flex', gap: 14 }}>
        {timeline.map((t) => {
          const p = interpolate(f, [t.start, t.end], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })
          const on = f >= t.start && f < t.end
          return (
            <div key={t.i} style={{ flex: t.end - t.start, display: 'flex', flexDirection: 'column', gap: 7 }}>
              <div style={{ fontFamily: sans, fontSize: 15, fontWeight: on ? 600 : 400, color: on ? c.green : c.dim }}>
                {t.ch.title}
              </div>
              <div style={{ height: 3, borderRadius: 2, background: 'rgba(255,255,255,0.08)', overflow: 'hidden' }}>
                <div
                  style={{
                    width: `${p * 100}%`,
                    height: '100%',
                    background: `linear-gradient(90deg, ${c.green}, ${c.cyan})`,
                  }}
                />
              </div>
            </div>
          )
        })}
      </div>
    </AbsoluteFill>
  )
}

const Intro: React.FC = () => {
  const f = useCurrentFrame()
  const out = fade(f, INTRO - 14, INTRO)
  return (
    <AbsoluteFill
      style={{
        alignItems: 'center',
        justifyContent: 'center',
        flexDirection: 'column',
        gap: 28,
        opacity: 1 - out,
        transform: `translateY(${out * -10}px)`,
      }}
    >
      <div style={{ display: 'flex', alignItems: 'center', gap: 32 }}>
        <Logo size={114} draw={interpolate(f, [0, 28], [0, 1], { extrapolateRight: 'clamp' })} glow={22} />
        <div style={{ fontFamily: sans, fontWeight: 800, fontSize: 114, letterSpacing: '-0.045em', lineHeight: 1, opacity: fade(f, 6, 18) }}>
          <Glint a={16} b={58}>Twin</Glint>
        </div>
      </div>
      <Words text="Two-minute product tour" size={34} weight={400} color={c.muted} align="center" at={16} stagger={2} tracking={-0.015} />
    </AbsoluteFill>
  )
}

const End: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const s = spring({ frame: f, fps, config: { damping: 24, mass: 0.85 } })
  const qrIn = spring({ frame: f - 14, fps, config: { damping: 24, mass: 0.9 } })
  return (
    <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center', flexDirection: 'column', gap: 24 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 30, opacity: s, transform: `translateY(${(1 - s) * 16}px)` }}>
        <Logo size={104} glow={24} draw={interpolate(f, [0, 28], [0, 1], { extrapolateRight: 'clamp' })} />
        <div style={{ fontFamily: sans, fontWeight: 800, fontSize: 108, letterSpacing: '-0.045em', lineHeight: 1 }}>
          <Glint a={16} b={58}>Twin</Glint>
        </div>
      </div>
      <Words
        text="Physical Android and iPhone, side by side on your Mac."
        size={36}
        weight={500}
        color={c.muted}
        align="center"
        at={10}
        stagger={2}
        tracking={-0.018}
        accent={{ Android: c.green, iPhone: c.cyan }}
      />
      <div
        style={{
          display: 'flex',
          flexDirection: 'column',
          alignItems: 'center',
          gap: 18,
          marginTop: 18,
          opacity: Math.min(1, qrIn * 1.4),
          transform: `translateY(${(1 - qrIn) * 18}px) scale(${0.96 + qrIn * 0.04})`,
        }}
      >
        <div style={{ padding: 14, borderRadius: 22, background: '#ffffff', boxShadow: '0 0 0 1px rgba(255,255,255,0.2)' }}>
          <Img src={staticFile('assets/repo-qr.svg')} style={{ width: 176, height: 176, display: 'block', borderRadius: 8 }} />
        </div>
        <div style={{ fontFamily: mono, fontSize: 28, fontWeight: 600, color: c.text }}>
          github.com/ovitrif/twin
        </div>
      </div>
      <div style={{ display: 'flex', gap: 32, fontFamily: sans, fontSize: 19, color: c.dim, opacity: fade(f, 32, 46) }}>
        <span>ovitrif.com/apps/twin</span>
        <span>Apple silicon</span>
        <span>macOS &amp; Linux CLI</span>
        <span>MIT Open Source</span>
      </div>
    </AbsoluteFill>
  )
}

export const Walkthrough: React.FC<{ bgVariant?: BgVariant }> = ({ bgVariant = 'website' }) => (
  <AbsoluteFill style={{ background: c.bg }}>
    <Backdrop glow={0.85} variant={bgVariant} />
    <Sequence durationInFrames={INTRO}>
      <Intro />
    </Sequence>
    {timeline.map((t) => (
      <React.Fragment key={t.i}>
        <Sequence from={t.start} durationInFrames={CARD}>
          <ChapterCard n={t.i} total={CHAPTERS.length} title={t.ch.title} />
        </Sequence>
        {t.shots.map((s) => (
          <Sequence key={s.at} from={s.at} durationInFrames={s.dur}>
            {s.shot.kind === 'video' ? (
              <VideoShotView shot={s.shot} dur={s.dur} chapter={t.ch.title} />
            ) : s.shot.kind === 'mirror' ? (
              <MirrorShotView shot={s.shot} dur={s.dur} chapter={t.ch.title} />
            ) : (
              <CliShotView shot={s.shot} dur={s.dur} chapter={t.ch.title} />
            )}
          </Sequence>
        ))}
      </React.Fragment>
    ))}
    <Sequence from={WALK_FRAMES - OUTRO}>
      <End />
    </Sequence>
    <Chrome />
    <Music src="audio/walk-music.wav" cues={CUES} base={0.56} under={0.24} total={WALK_FRAMES} fadeOut={60} />
    <Sfx hits={HITS} />
    <Voice cues={CUES} />
  </AbsoluteFill>
)
