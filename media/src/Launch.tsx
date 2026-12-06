import React from 'react'
import { AbsoluteFill, Img, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from 'remotion'
import {
  AppWindow,
  Backdrop,
  type BarVariant,
  type BgVariant,
  Clip,
  Glint,
  HeroTitle,
  Lights,
  Logo,
  MacCursor,
  MacMenuBar,
  MirrorTitleBar,
  TouchDot,
  Typed,
  Words,
  ease,
  fade,
} from './kit'
import { type Cue, type Hit, Music, Sfx, Voice, checkCues } from './sound'
import { c, mono, sans } from './theme'
import timing from './timing.json'

const {
  hook: HOOK,
  tease: TEASE,
  brand: BRAND,
  capture: CAPTURE,
  cli: CLI,
  pair: PAIR,
  menubar: MENUBAR,
  outro: OUTRO,
} = timing.launch

const AT = {
  hook: 0,
  tease: HOOK,
  brand: HOOK + TEASE,
  capture: HOOK + TEASE + BRAND,
  cli: HOOK + TEASE + BRAND + CAPTURE,
  pair: HOOK + TEASE + BRAND + CAPTURE + CLI,
  menubar: HOOK + TEASE + BRAND + CAPTURE + CLI + PAIR,
  outro: HOOK + TEASE + BRAND + CAPTURE + CLI + PAIR + MENUBAR,
}

export const LAUNCH_FRAMES = AT.outro + OUTRO

type FlashItem = {
  src: string
  w: number
  h: number
  label: string
  tint: string
  framed?: boolean
}

const TEASE_FLASHES: FlashItem[] = [
  { src: 'footage/stills/capture-recording.png', w: 585, h: 780, label: 'Zero-permission 60 fps', tint: c.green },
  { src: 'footage/stills/capture-toast.png', w: 585, h: 780, label: 'Inline trim & PR drag', tint: c.cyan },
  { src: 'footage/stills/pair-qr.png', w: 500, h: 728, label: 'One-scan Wi-Fi pair', tint: c.green },
  { src: 'footage/stills/win-devices.png', w: 1060, h: 740, label: 'Unified device hub', tint: c.cyan, framed: true },
]

/** Scene 1b: 4 rapid percussion-synced app screenshot flashes right before the Meet Twin reveal. */
const TeaseScene: React.FC = () => {
  const f = useCurrentFrame()
  const len = Math.floor(TEASE / TEASE_FLASHES.length)
  const i = Math.min(TEASE_FLASHES.length - 1, Math.floor(f / len))
  const local = f - i * len
  const flash = interpolate(local, [0, 5], [0.24, 0], { extrapolateRight: 'clamp' })
  const push = interpolate(local, [0, len], [1.045, 1.0], { extrapolateRight: 'clamp', easing: ease })
  const item = TEASE_FLASHES[i]

  return (
    <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center' }}>
      <div style={{ transform: `scale(${push})`, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 22 }}>
        {item.framed ? (
          <AppWindow width={item.w} height={item.h} radius={16}>
            <Img src={staticFile(item.src)} style={{ width: item.w, height: item.h, display: 'block', objectFit: 'contain' }} />
          </AppWindow>
        ) : (
          <Img src={staticFile(item.src)} style={{ width: item.w, height: item.h, display: 'block', objectFit: 'contain' }} />
        )}
        <div
          style={{
            fontFamily: sans,
            fontSize: 22,
            fontWeight: 600,
            letterSpacing: '-0.015em',
            color: c.muted,
          }}
        >
          {item.label}
        </div>
      </div>
      <AbsoluteFill style={{ background: item.tint, opacity: flash, pointerEvents: 'none' }} />
    </AbsoluteFill>
  )
}

/** Scene 1: Live side-by-side Android + iPhone hook with Twin's real single-phone floating title bar. */
const HookScene: React.FC<{ barVariant: BarVariant }> = ({ barVariant }) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const phonesIn = spring({ frame: f + 6, fps, config: { damping: 22, mass: 0.9 } })
  const out = fade(f, HOOK - 12, HOOK)
  const barVis = fade(f, 42, 54) * (1 - fade(f, 150, 164))

  // Smooth single-bar glide at a rock-solid fixed top=-34 baseline (zero phone drift/jump between states).
  const isSwitch = barVariant === 'hover-switch'
  const slideT = isSwitch
    ? interpolate(f, [90, 106], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
    : 0
  const barLeft = interpolate(slideT, [0, 1], [0, 336]) // 318 (Android width) + 18 (gap) = 336
  const barWidth = interpolate(slideT, [0, 1], [318, 327])
  const barTitle = slideT < 0.5 ? 'Pixel 10 Pro' : 'iPhone'

  const cursorX = isSwitch
    ? interpolate(f, [36, 52, 88, 106], [80, 175, 175, 495], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
    : interpolate(f, [36, 52], [80, 175], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
  const cursorY = isSwitch
    ? interpolate(f, [36, 52, 88, 106], [300, 190, 190, 210], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
    : interpolate(f, [36, 52], [300, 190], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
  const cursorVis = fade(f, 34, 46) * (1 - fade(f, 150, 162))

  return (
    <AbsoluteFill
      style={{
        opacity: 1 - out,
        transform: `translateY(${out * -12}px)`,
      }}
    >
      <div
        style={{
          position: 'absolute',
          left: 124,
          top: 0,
          bottom: 0,
          width: 820,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 26,
        }}
      >
        <div style={{ display: 'flex', alignItems: 'center', gap: 14, opacity: fade(f, 0, 8, 0.7, 1) }}>
          <Logo size={42} plate={false} />
          <span style={{ fontFamily: sans, fontSize: 32, fontWeight: 800, letterSpacing: '-0.03em', color: c.text }}>
            Twin
          </span>
        </div>

        <HeroTitle lead="Physical Android & iPhone," accent="live at 60 fps." size={66} at={0} />

        <div
          style={{
            fontFamily: sans,
            fontSize: 27,
            lineHeight: 1.42,
            color: c.muted,
            opacity: fade(f, 14, 26),
            transform: `translateY(${(1 - fade(f, 14, 26)) * 10}px)`,
          }}
        >
          Touch, type, and paste in one window—even in the EU.
        </div>

        <div
          style={{
            display: 'flex',
            flexWrap: 'wrap',
            gap: 30,
            marginTop: 10,
            paddingTop: 22,
            borderTop: `1px solid ${c.line}`,
            fontFamily: sans,
            fontSize: 20,
            fontWeight: 600,
            color: c.muted,
            opacity: fade(f, 22, 34),
          }}
        >
          <span style={{ color: c.green }}>iOS and Android</span>
          <span style={{ color: c.cyan }}>USB and Wi-Fi</span>
          <span>60+ FPS</span>
          <span>Open Source</span>
        </div>
      </div>

      {/* Live side-by-side phones anchored cleanly on the right (zero drift/jump) */}
      <div
        style={{
          position: 'absolute',
          right: 112,
          top: 174,
          opacity: Math.min(1, phonesIn * 1.35),
          transform: `translateY(${(1 - phonesIn) * 28}px) scale(${0.96 + phonesIn * 0.04})`,
        }}
      >
        <div style={{ display: 'flex', gap: 18, alignItems: 'center', position: 'relative' }}>
          {/* Single real 28px MirrorTitleBar gliding smoothly from Android to iPhone at exact top=-34 */}
          <MirrorTitleBar
            left={barLeft}
            width={barWidth}
            title={barTitle}
            opacity={barVis}
            yOffset={(1 - barVis) * 6}
          />

          {/* Android phone */}
          <div style={{ position: 'relative', width: 318, height: 710 }}>
            <div
              style={{
                position: 'relative',
                width: 318,
                height: 710,
                borderRadius: 42,
                overflow: 'hidden',
                boxShadow: '0 0 0 1px rgba(255,255,255,0.15)',
              }}
            >
              <Img src={staticFile('assets/hero-android.webp')} style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
              <TouchDot x={165} y={480} at={30} />
            </div>
          </div>

          {/* iPhone */}
          <div style={{ position: 'relative', width: 327, height: 710 }}>
            <div
              style={{
                position: 'relative',
                width: 327,
                height: 710,
                borderRadius: 44,
                overflow: 'hidden',
                boxShadow: '0 0 0 1px rgba(255,255,255,0.15)',
              }}
            >
              <Img src={staticFile('assets/hero-iphone.webp')} style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
              <TouchDot x={170} y={420} at={46} />
            </div>
          </div>

          <MacCursor x={cursorX} y={cursorY} opacity={cursorVis} />
        </div>
      </div>
    </AbsoluteFill>
  )
}

/** Scene 2: Clean brand reveal with animated Twin Cast mark and three value pillars. */
const BrandScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const enter = spring({ frame: f - 1, fps, config: { damping: 22, mass: 0.8 } })
  const out = fade(f, BRAND - 12, BRAND)
  const cards = fade(f, 30, 46)

  return (
    <AbsoluteFill
      style={{
        alignItems: 'center',
        justifyContent: 'center',
        flexDirection: 'column',
        gap: 34,
        opacity: 1 - out,
        transform: `translateY(${out * -12}px)`,
      }}
    >
      <div
        style={{
          display: 'flex',
          alignItems: 'center',
          gap: 34,
          opacity: Math.min(1, enter * 1.4),
          transform: `translateY(${(1 - enter) * 20}px)`,
        }}
      >
        <Logo size={118} draw={interpolate(f, [2, 30], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })} glow={22} />
        <div style={{ fontFamily: sans, fontWeight: 800, fontSize: 126, letterSpacing: '-0.045em', lineHeight: 1 }}>
          <Glint a={14} b={62}>Twin</Glint>
        </div>
      </div>

      <Words
        text="Physical Android and iPhone in one borderless window."
        size={40}
        weight={500}
        color={c.muted}
        align="center"
        at={14}
        stagger={2}
        tracking={-0.02}
        accent={{ Android: c.green, iPhone: c.cyan }}
      />

      <div
        style={{
          display: 'flex',
          gap: 54,
          marginTop: 24,
          paddingTop: 26,
          borderTop: `1px solid ${c.line}`,
          opacity: cards,
          transform: `translateY(${(1 - cards) * 14}px)`,
        }}
      >
        {[
          { label: 'Live touch & typing', color: c.green },
          { label: 'Shared ⌘V clipboard', color: c.cyan },
          { label: 'Works in the EU', color: c.text },
        ].map((item, i) => (
          <div key={i} style={{ fontFamily: sans, fontSize: 23, fontWeight: 600, color: item.color }}>
            {item.label}
          </div>
        ))}
      </div>
    </AbsoluteFill>
  )
}

/** Scene 3: Zero-permission 60 fps Capture & inline Trim showcase. */
const CaptureScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const enter = spring({ frame: f, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, CAPTURE - 12, CAPTURE)

  // Exact 668:890 aspect ratio from capture-web.mjs (includes full expanded Trim panel with zero clipping)
  const w = 640
  const h = 853
  const step = f < 92 ? 0 : f < 194 ? 1 : 2

  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <div
        style={{
          position: 'absolute',
          left: 130,
          top: 0,
          bottom: 0,
          width: 820,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 26,
        }}
      >
        <HeroTitle lead="PR-ready bug clips," accent="zero permission prompts." size={66} at={2} lineHeight={1.05} />

        <div
          style={{
            fontFamily: sans,
            fontSize: 27,
            lineHeight: 1.44,
            color: c.muted,
            opacity: fade(f, 12, 24),
            transform: `translateY(${(1 - fade(f, 12, 24)) * 10}px)`,
          }}
        >
          Encodes Twin&apos;s own frames—no macOS screen recording.
        </div>

        <div style={{ display: 'flex', flexDirection: 'column', gap: 18, marginTop: 12, opacity: fade(f, 20, 32) }}>
          {[
            { title: 'Target Both, Android, or iPhone', active: step === 0, color: c.cyan },
            { title: 'Shoot ⌘S, record 60 fps ⌘R', active: step === 1, color: c.green },
            { title: 'Trim inline, drag to PRs', active: step === 2, color: c.cyan },
          ].map((item, idx) => (
            <div
              key={idx}
              style={{
                borderLeft: `3px solid ${item.active ? item.color : 'rgba(255,255,255,0.18)'}`,
                paddingLeft: 20,
                opacity: item.active ? 1 : 0.62,
                fontFamily: sans,
                fontSize: 24,
                fontWeight: 600,
                color: c.text,
              }}
            >
              {item.title}
            </div>
          ))}
        </div>
      </div>

      {/* Pure floating alpha-transparent Capture footage — ZERO wrapper box or frame, ZERO Trim cutout */}
      <div
        style={{
          position: 'absolute',
          right: 118,
          top: (1080 - h) / 2,
          opacity: Math.min(1, enter * 1.4),
          transform: `translateY(${(1 - enter) * 20}px)`,
        }}
      >
        <Clip src="04-capture" from={0.15} rate={2.19} width={w} height={h} />
      </div>
    </AbsoluteFill>
  )
}

/** Scene 4: Razor-sharp vector CLI terminal for Claude Code, Codex, and CI. */
const CliScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const termIn = spring({ frame: f - 4, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, CLI - 12, CLI)

  const cmd1 = 'twin shot both'
  const cmd2 = 'twin record start both && sleep 4 && twin record stop'
  const cmd3 = 'twin iphone ui --json'

  const out1 = fade(f, 34, 42)
  const line2 = fade(f, 62, 68)
  const out2 = fade(f, 118, 126)
  const line3 = fade(f, 146, 152)
  const out3 = fade(f, 188, 198)

  return (
    <AbsoluteFill
      style={{
        alignItems: 'center',
        justifyContent: 'center',
        flexDirection: 'column',
        gap: 26,
        opacity: 1 - out,
        transform: `translateY(${out * -12}px)`,
      }}
    >
      <div style={{ maxWidth: 1180, textAlign: 'center', display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 14 }}>
        <HeroTitle lead="Give AI agents" accent="eyes on real hardware." size={64} align="center" at={2} lineHeight={1.04} />
        <div
          style={{
            fontFamily: sans,
            fontSize: 25,
            lineHeight: 1.4,
            color: c.muted,
            opacity: fade(f, 12, 24),
            transform: `translateY(${(1 - fade(f, 12, 24)) * 8}px)`,
          }}
        >
          Drive Claude Code, Codex, and CI over a local socket.
        </div>
      </div>

      <div
        style={{
          width: 1160,
          borderRadius: 16,
          overflow: 'hidden',
          background: c.surface,
          border: '1px solid rgba(255,255,255,0.10)',
          boxShadow: 'inset 0 1px 0 rgba(225,230,245,0.18)',
          opacity: Math.min(1, termIn * 1.4),
          transform: `translateY(${(1 - termIn) * 24}px) scale(${0.975 + termIn * 0.025})`,
        }}
      >
        <div
          style={{
            height: 40,
            background: 'rgba(0,0,0,0.22)',
            borderBottom: '1px solid rgba(255,255,255,0.08)',
            position: 'relative',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            fontFamily: mono,
            fontSize: 13.5,
            color: c.dim,
          }}
        >
          <Lights cy={20} />
          <span>twin cli</span>
        </div>

        <div
          style={{
            padding: '26px 34px 30px',
            fontFamily: mono,
            fontSize: 21,
            lineHeight: 1.62,
            display: 'flex',
            flexDirection: 'column',
            gap: 8,
            minHeight: 324,
          }}
        >
          <div style={{ display: 'flex', gap: 14 }}>
            <span style={{ color: c.green }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text={cmd1} at={12} dur={20} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.cyan, opacity: out1, transform: `translateY(${(1 - out1) * 5}px)` }}>
            ~/Downloads/qa/2026-12-06/18.04.12 both.png
          </div>

          <div style={{ height: 8 }} />

          <div style={{ display: 'flex', gap: 14, opacity: line2 }}>
            <span style={{ color: c.green }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text={cmd2} at={66} dur={48} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.cyan, opacity: out2, transform: `translateY(${(1 - out2) * 5}px)` }}>
            ~/Downloads/qa/2026-12-06/18.04.17 both.mp4
          </div>

          <div style={{ height: 8 }} />

          <div style={{ display: 'flex', gap: 14, opacity: line3 }}>
            <span style={{ color: c.cyan }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text={cmd3} at={150} dur={34} color={c.cyan} />
            </span>
          </div>
          <div
            style={{
              paddingLeft: 26,
              color: c.muted,
              opacity: out3,
              transform: `translateY(${(1 - out3) * 5}px)`,
              display: 'flex',
              flexDirection: 'column',
              gap: 2,
              fontSize: 17.5,
            }}
          >
            <span>
              {'[{ '}
              <span style={{ color: c.green }}>&quot;index&quot;</span>: <span style={{ color: c.text }}>0</span>,{' '}
              <span style={{ color: c.green }}>&quot;label&quot;</span>: <span style={{ color: c.text }}>&quot;Send&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;traits&quot;</span>: <span style={{ color: c.text }}>&quot;Button&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;identifier&quot;</span>: <span style={{ color: c.text }}>&quot;send_btn&quot;</span>
              {' },'}
            </span>
            <span>
              {' { '}
              <span style={{ color: c.green }}>&quot;index&quot;</span>: <span style={{ color: c.text }}>1</span>,{' '}
              <span style={{ color: c.green }}>&quot;label&quot;</span>: <span style={{ color: c.text }}>&quot;Receive&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;traits&quot;</span>: <span style={{ color: c.text }}>&quot;Button&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;identifier&quot;</span>: <span style={{ color: c.text }}>&quot;recv_btn&quot;</span>
              {' }]'}
            </span>
          </div>
        </div>
      </div>

      <div style={{ display: 'flex', gap: 38, fontFamily: sans, fontSize: 20, fontWeight: 600, color: c.muted, opacity: fade(f, 20, 32) }}>
        <span style={{ color: c.green }}>Fast Unix socket</span>
        <span style={{ color: c.cyan }}>VoiceOver UI JSON</span>
        <span style={{ color: c.text }}>Claude Code &amp; Codex</span>
        <span>macOS &amp; Linux CLI</span>
      </div>
    </AbsoluteFill>
  )
}

/** Scene 5: Wireless Android QR pairing using real Twin drive footage. */
const PairScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const enter = spring({ frame: f, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, PAIR - 12, PAIR)

  const w = 504
  const h = 734

  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <div
        style={{
          position: 'absolute',
          left: 130,
          top: 0,
          bottom: 0,
          width: 820,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 26,
        }}
      >
        <HeroTitle lead="Wireless Android," accent="in one QR scan." size={68} at={2} lineHeight={1.05} />

        <div
          style={{
            fontFamily: sans,
            fontSize: 27,
            lineHeight: 1.44,
            color: c.muted,
            opacity: fade(f, 12, 24),
            transform: `translateY(${(1 - fade(f, 12, 24)) * 10}px)`,
          }}
        >
          Scan from Wireless debugging—no cables or SDK setup.
        </div>

        <div
          style={{
            display: 'flex',
            gap: 34,
            marginTop: 10,
            paddingTop: 22,
            borderTop: `1px solid ${c.line}`,
            fontFamily: sans,
            fontSize: 20,
            fontWeight: 600,
            opacity: fade(f, 20, 32),
          }}
        >
          <span style={{ color: c.green }}>Bundled adb</span>
          <span style={{ color: c.cyan }}>mDNS discovery</span>
          <span style={{ color: c.muted }}>Auto-reconnect</span>
        </div>
      </div>

      <div
        style={{
          position: 'absolute',
          right: 196,
          top: (1080 - h) / 2,
          opacity: Math.min(1, enter * 1.4),
          transform: `translateY(${(1 - enter) * 22}px) scale(${0.975 + enter * 0.025})`,
        }}
      >
        <Clip src="02-pair" from={0.5} rate={1.12} width={w} height={h} />
      </div>
    </AbsoluteFill>
  )
}

/** Scene 6: Authentic macOS menu bar with real 2x Retina Popover (1:1) and Detached Window. */
const MenuBarScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const popIn = spring({ frame: f - 2, fps, config: { damping: 24, mass: 0.9 } })
  const winIn = spring({ frame: f - 14, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, MENUBAR - 12, MENUBAR)

  const popW = 488
  const popH = 711
  const popLeft = 636
  const winW = 660
  const winH = 460

  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <MacMenuBar trayX={popLeft + popW / 2} />

      <div
        style={{
          position: 'absolute',
          left: 100,
          top: 36,
          bottom: 0,
          width: 496,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 24,
        }}
      >
        <HeroTitle lead="One device hub," accent="in your menu bar." size={58} at={2} lineHeight={1.05} />
        <div
          style={{
            fontFamily: sans,
            fontSize: 26,
            lineHeight: 1.44,
            color: c.muted,
            opacity: fade(f, 12, 24),
            transform: `translateY(${(1 - fade(f, 12, 24)) * 10}px)`,
          }}
        >
          Physical phones, AVDs, and iOS simulators together.
        </div>
        <div
          style={{
            display: 'flex',
            gap: 26,
            marginTop: 8,
            paddingTop: 20,
            borderTop: `1px solid ${c.line}`,
            fontFamily: sans,
            fontSize: 19,
            fontWeight: 600,
            opacity: fade(f, 22, 34),
          }}
        >
          <span style={{ color: c.green }}>One-click side by side</span>
          <span style={{ color: c.cyan }}>Detach to Dock</span>
        </div>
      </div>

      {/* Real Twin popover hanging directly under the menu bar Twin icon */}
      <div
        style={{
          position: 'absolute',
          left: popLeft,
          top: 38,
          opacity: Math.min(1, popIn * 1.4),
          transform: `translateY(${(1 - popIn) * 16}px)`,
        }}
      >
        <Clip src="01-popover" from={0.1} rate={1.35} width={popW} height={popH} />
      </div>

      {/* Real Twin detached window */}
      <div
        style={{
          position: 'absolute',
          left: 1170,
          top: 214,
          width: winW,
          display: 'flex',
          flexDirection: 'column',
          gap: 20,
          opacity: Math.min(1, winIn * 1.4),
          transform: `translateY(${(1 - winIn) * 22}px)`,
        }}
      >
        <AppWindow width={winW} height={winH} radius={14}>
          <Clip src="03-window" from={0.2} rate={1.3} width={winW} height={winH} />
        </AppWindow>
        <div
          style={{
            display: 'flex',
            justifyContent: 'space-between',
            borderTop: `1px solid ${c.line}`,
            paddingTop: 14,
            fontFamily: sans,
            fontSize: 18,
            color: c.muted,
            opacity: fade(f, 30, 42),
          }}
        >
          <span style={{ color: c.text, fontWeight: 600 }}>Open as window</span>
          <span>Stays in your Dock</span>
        </div>
      </div>
    </AbsoluteFill>
  )
}

/** Scene 7: Clean, confident outro with scannable repo QR code and repository URL underneath. */
const OutroScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const s = spring({ frame: f, fps, config: { damping: 24, mass: 0.85 } })
  const qrIn = spring({ frame: f - 10, fps, config: { damping: 24, mass: 0.9 } })
  return (
    <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center', flexDirection: 'column', gap: 24 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 30, opacity: s, transform: `translateY(${(1 - s) * 16}px)` }}>
        <Logo size={104} draw={interpolate(f, [0, 26], [0, 1], { extrapolateRight: 'clamp' })} glow={24} />
        <div style={{ fontFamily: sans, fontWeight: 800, fontSize: 110, letterSpacing: '-0.045em', lineHeight: 1 }}>
          <Glint a={12} b={56}>Twin</Glint>
        </div>
      </div>

      <Words
        text="Physical Android and iPhone, side by side on your Mac."
        size={36}
        weight={500}
        color={c.muted}
        align="center"
        at={8}
        stagger={2}
        tracking={-0.018}
        accent={{ Android: c.green, iPhone: c.cyan }}
      />

      {/* Scannable repository QR code with repo URL directly underneath */}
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
        <div
          style={{
            padding: 14,
            borderRadius: 22,
            background: '#ffffff',
            boxShadow: '0 0 0 1px rgba(255,255,255,0.2)',
          }}
        >
          <Img src={staticFile('assets/repo-qr.svg')} style={{ width: 176, height: 176, display: 'block', borderRadius: 8 }} />
        </div>
        <div
          style={{
            fontFamily: mono,
            fontSize: 28,
            fontWeight: 600,
            color: c.text,
            letterSpacing: '-0.01em',
          }}
        >
          github.com/ovitrif/twin
        </div>
      </div>

      <div
        style={{
          display: 'flex',
          gap: 32,
          fontFamily: sans,
          fontSize: 19,
          color: c.dim,
          marginTop: 6,
          opacity: fade(f, 26, 40),
        }}
      >
        <span>ovitrif.com/apps/twin</span>
        <span>Apple silicon</span>
        <span>macOS &amp; Linux CLI</span>
        <span>MIT Open Source</span>
      </div>
    </AbsoluteFill>
  )
}

const CUES: Cue[] = checkCues(
  [
    { id: 'launch-hook', at: AT.hook + 8 },
    { id: 'launch-brand', at: AT.brand + 10 },
    { id: 'launch-capture', at: AT.capture + 8 },
    { id: 'launch-cli', at: AT.cli + 8 },
    { id: 'launch-pair', at: AT.pair + 8 },
    { id: 'launch-menubar', at: AT.menubar + 8 },
    { id: 'launch-outro', at: AT.outro + 10 },
  ],
  LAUNCH_FRAMES,
)

// Bespoke Twin tactile attention SFX synced to touches, rapid screenshot flashes, reveal, and actions.
const TEASE_STEP = Math.floor(TEASE / TEASE_FLASHES.length)
const HITS: Hit[] = [
  { name: 'tap', at: AT.hook + 30, volume: 0.44 },
  { name: 'tap', at: AT.hook + 46, volume: 0.44 },
  { name: 'tap', at: AT.hook + 90, volume: 0.36 },
  { name: 'ping1', at: AT.tease, volume: 0.68 },
  { name: 'ping2', at: AT.tease + TEASE_STEP, volume: 0.70 },
  { name: 'ping3', at: AT.tease + TEASE_STEP * 2, volume: 0.74 },
  { name: 'ping4', at: AT.tease + TEASE_STEP * 3, volume: 0.78 },
  { name: 'reveal', at: AT.brand + 1, volume: 0.80 },
  { name: 'slide', at: AT.capture - 2, volume: 0.56 },
  { name: 'shutter', at: AT.capture + 66, volume: 0.64 },
  { name: 'tap', at: AT.capture + 114, volume: 0.40 },
  { name: 'tap', at: AT.capture + 150, volume: 0.40 },
  { name: 'slide2', at: AT.cli - 2, volume: 0.56 },
  { name: 'tap', at: AT.cli + 34, volume: 0.42 },
  { name: 'tap', at: AT.cli + 118, volume: 0.42 },
  { name: 'tap', at: AT.cli + 188, volume: 0.42 },
  { name: 'slide', at: AT.pair - 2, volume: 0.56 },
  { name: 'tap', at: AT.pair + 44, volume: 0.44 },
  { name: 'slide2', at: AT.menubar - 2, volume: 0.56 },
  { name: 'tap', at: AT.menubar + 14, volume: 0.42 },
  { name: 'reveal', at: AT.outro + 1, volume: 0.64 },
  { name: 'chime', at: AT.outro + 12, volume: 0.56 },
]

export type LaunchProps = {
  bgVariant?: BgVariant
  barVariant?: BarVariant
}

export const Launch: React.FC<LaunchProps> = ({ bgVariant = 'website', barVariant = 'hover-switch' }) => (
  <AbsoluteFill style={{ background: c.bg }}>
    <Backdrop glow={0.95} variant={bgVariant} />
    <Sequence from={AT.hook} durationInFrames={HOOK}>
      <HookScene barVariant={barVariant} />
    </Sequence>
    <Sequence from={AT.tease} durationInFrames={TEASE}>
      <TeaseScene />
    </Sequence>
    <Sequence from={AT.brand} durationInFrames={BRAND}>
      <BrandScene />
    </Sequence>
    <Sequence from={AT.capture} durationInFrames={CAPTURE}>
      <CaptureScene />
    </Sequence>
    <Sequence from={AT.cli} durationInFrames={CLI}>
      <CliScene />
    </Sequence>
    <Sequence from={AT.pair} durationInFrames={PAIR}>
      <PairScene />
    </Sequence>
    <Sequence from={AT.menubar} durationInFrames={MENUBAR}>
      <MenuBarScene />
    </Sequence>
    <Sequence from={AT.outro} durationInFrames={OUTRO}>
      <OutroScene />
    </Sequence>
    <Music src="audio/launch-music.wav" cues={CUES} base={0.72} under={0.30} total={LAUNCH_FRAMES} fadeOut={30} />
    <Sfx hits={HITS} />
    <Voice cues={CUES} />
  </AbsoluteFill>
)
