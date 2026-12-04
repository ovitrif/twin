import React from 'react'
import { AbsoluteFill, Img, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from 'remotion'
import {
  AppWindow,
  Backdrop,
  type BarVariant,
  type BgVariant,
  Clip,
  Glint,
  Kbd,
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
  brand: BRAND,
  menubar: MENUBAR,
  pair: PAIR,
  capture: CAPTURE,
  cli: CLI,
  outro: OUTRO,
} = timing.launch

const AT = {
  hook: 0,
  brand: HOOK,
  menubar: HOOK + BRAND,
  pair: HOOK + BRAND + MENUBAR,
  capture: HOOK + BRAND + MENUBAR + PAIR,
  cli: HOOK + BRAND + MENUBAR + PAIR + CAPTURE,
  outro: HOOK + BRAND + MENUBAR + PAIR + CAPTURE + CLI,
}

export const LAUNCH_FRAMES = AT.outro + OUTRO

/** Scene 1: Live side-by-side Android + iPhone hook with Twin's real per-phone floating title bar. */
const HookScene: React.FC<{ barVariant: BarVariant }> = ({ barVariant }) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const phonesIn = spring({ frame: f + 6, fps, config: { damping: 22, mass: 0.9 } })
  const out = fade(f, HOOK - 14, HOOK)
  const barVis = fade(f, 58, 70) * (1 - fade(f, 168, 182))

  // Smooth single-bar glide at a rock-solid fixed top=-34 baseline (zero phone drift/jump between states).
  const isSwitch = barVariant === 'hover-switch'
  const slideT = isSwitch
    ? interpolate(f, [110, 126], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
    : 0
  const barLeft = interpolate(slideT, [0, 1], [0, 336]) // 318 (Android width) + 18 (gap) = 336
  const barWidth = interpolate(slideT, [0, 1], [318, 327])
  const barTitle = slideT < 0.5 ? 'Pixel 10 Pro' : 'iPhone'

  const cursorX = isSwitch
    ? interpolate(f, [52, 68, 108, 126], [80, 175, 175, 495], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
    : interpolate(f, [52, 68], [80, 175], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
  const cursorY = isSwitch
    ? interpolate(f, [52, 68, 108, 126], [300, 190, 190, 210], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
    : interpolate(f, [52, 68], [300, 190], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
  const cursorVis = fade(f, 50, 62) * (1 - fade(f, 168, 180))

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
          left: 130,
          top: 0,
          bottom: 0,
          width: 760,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 28,
        }}
      >
        <div style={{ display: 'flex', alignItems: 'center', gap: 14, opacity: fade(f, 0, 8, 0.7, 1) }}>
          <Logo size={42} plate />
          <span style={{ fontFamily: sans, fontSize: 22, fontWeight: 700, letterSpacing: '-0.02em', color: c.text }}>
            Twin
          </span>
        </div>

        <Words
          text="Control your Android and iPhone side by side on your Mac."
          size={64}
          weight={800}
          at={0}
          stagger={2}
          tracking={-0.038}
          lineHeight={1.04}
          gradient
        />

        <div
          style={{
            fontFamily: sans,
            fontSize: 25,
            lineHeight: 1.48,
            color: c.muted,
            maxWidth: 660,
            opacity: fade(f, 16, 30),
            transform: `translateY(${(1 - fade(f, 16, 30)) * 10}px)`,
          }}
        >
          Live touch, typing, and shared clipboard at 60+ fps in one borderless window.
        </div>

        <div
          style={{
            display: 'flex',
            flexWrap: 'wrap',
            gap: 28,
            marginTop: 10,
            paddingTop: 22,
            borderTop: `1px solid ${c.line}`,
            fontFamily: sans,
            fontSize: 19,
            fontWeight: 500,
            color: c.muted,
            opacity: fade(f, 26, 40),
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
          right: 120,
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
              <TouchDot x={165} y={480} at={38} />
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
              <TouchDot x={170} y={420} at={54} />
            </div>
          </div>

          <MacCursor x={cursorX} y={cursorY} opacity={cursorVis} />
        </div>
      </div>
    </AbsoluteFill>
  )
}

/** Scene 2: Clean brand reveal with animated Twin Cast mark. */
const BrandScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const enter = spring({ frame: f - 2, fps, config: { damping: 24, mass: 0.85 } })
  const out = fade(f, BRAND - 14, BRAND)
  const cards = fade(f, 36, 54)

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
        <Logo size={118} draw={interpolate(f, [2, 34], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })} glow={22} />
        <div style={{ fontFamily: sans, fontWeight: 800, fontSize: 122, letterSpacing: '-0.045em', lineHeight: 1 }}>
          <Glint a={20} b={70}>Twin</Glint>
        </div>
      </div>

      <Words
        text="Android and iPhone, driven from your Mac."
        size={38}
        weight={500}
        color={c.muted}
        align="center"
        at={18}
        stagger={2}
        tracking={-0.02}
        accent={{ Android: c.green, iPhone: c.cyan }}
      />

      <div
        style={{
          display: 'flex',
          gap: 44,
          marginTop: 22,
          opacity: cards,
          transform: `translateY(${(1 - cards) * 14}px)`,
        }}
      >
        {[
          { title: 'Live touch and typing', sub: 'Click, drag, scroll, and type directly into either screen' },
          { title: 'Shared clipboard', sub: 'Paste with ⌘V and copy straight back from Android' },
          { title: 'Moves as one', sub: 'Both phones resize, rotate, and stay side by side' },
        ].map((item, i) => (
          <div
            key={i}
            style={{
              width: 340,
              borderTop: '1px solid rgba(255,255,255,0.11)',
              paddingTop: 18,
            }}
          >
            <div style={{ fontFamily: sans, fontSize: 21, fontWeight: 600, color: c.text }}>{item.title}</div>
            <div style={{ fontFamily: sans, fontSize: 17, color: c.muted, marginTop: 6, lineHeight: 1.45 }}>{item.sub}</div>
          </div>
        ))}
      </div>
    </AbsoluteFill>
  )
}

/** Scene 3: Authentic macOS menu bar with real 2x Retina Popover (1:1) and Detached Window. */
const MenuBarScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const popIn = spring({ frame: f - 2, fps, config: { damping: 24, mass: 0.9 } })
  const winIn = spring({ frame: f - 16, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, MENUBAR - 12, MENUBAR)

  const popW = 488
  const popH = 711
  const popLeft = 632
  const winW = 660
  const winH = 460

  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      {/* Twin tray icon aligns directly above the popover beak */}
      <MacMenuBar trayX={popLeft + popW / 2} />

      <div
        style={{
          position: 'absolute',
          left: 110,
          top: 36,
          bottom: 0,
          width: 470,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 24,
        }}
      >
        <Words
          text="One play button in your menu bar."
          size={54}
          weight={700}
          at={4}
          stagger={2}
          tracking={-0.035}
          gradient
        />
        <div
          style={{
            fontFamily: sans,
            fontSize: 24,
            lineHeight: 1.5,
            color: c.muted,
            opacity: fade(f, 14, 28),
            transform: `translateY(${(1 - fade(f, 14, 28)) * 10}px)`,
          }}
        >
          Launch Android phones, iPhones, emulators, and running simulators from one place, or detach as a standard macOS window.
        </div>
        <div style={{ display: 'flex', flexDirection: 'column', gap: 14, marginTop: 12, opacity: fade(f, 26, 40) }}>
          <div style={{ borderTop: '1px solid rgba(255,255,255,0.09)', paddingTop: 14, fontFamily: sans, fontSize: 18, color: c.text }}>
            Physical phones and Side by side
          </div>
          <div style={{ borderTop: '1px solid rgba(255,255,255,0.09)', paddingTop: 14, fontFamily: sans, fontSize: 18, color: c.text }}>
            Android AVDs and iOS simulators
          </div>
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
        <AppWindow width={popW} height={popH} radius={18} border={false}>
          <Clip src="01-popover" from={0.1} rate={1.3} width={popW} height={popH} />
        </AppWindow>
      </div>

      {/* Real Twin detached window */}
      <div
        style={{
          position: 'absolute',
          left: 1166,
          top: 214,
          width: winW,
          display: 'flex',
          flexDirection: 'column',
          gap: 24,
          opacity: Math.min(1, winIn * 1.4),
          transform: `translateY(${(1 - winIn) * 22}px)`,
        }}
      >
        <AppWindow width={winW} height={winH} radius={14}>
          <Clip src="03-window" from={0.2} rate={1.25} width={winW} height={winH} />
        </AppWindow>
        <div
          style={{
            display: 'flex',
            justifyContent: 'space-between',
            borderTop: '1px solid rgba(255,255,255,0.09)',
            paddingTop: 14,
            fontFamily: sans,
            fontSize: 17,
            color: c.muted,
            opacity: fade(f, 34, 48),
          }}
        >
          <span style={{ color: c.text, fontWeight: 600 }}>Open as window</span>
          <span>Lives in the Dock and reopens the way you left it</span>
        </div>
      </div>
    </AbsoluteFill>
  )
}

/** Scene 4: Wireless Android QR pairing using real Twin drive footage. */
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
          left: 150,
          top: 0,
          bottom: 0,
          width: 720,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 26,
        }}
      >
        <Words
          text="Pair Android over Wi-Fi in one scan."
          size={60}
          weight={700}
          at={4}
          stagger={2}
          tracking={-0.035}
          gradient
        />

        <div
          style={{
            fontFamily: sans,
            fontSize: 26,
            lineHeight: 1.5,
            color: c.muted,
            opacity: fade(f, 14, 28),
            transform: `translateY(${(1 - fade(f, 14, 28)) * 10}px)`,
          }}
        >
          Point your Android camera from Wireless debugging. Twin handles mDNS discovery, adb pair, adb connect, and automatic reconnects.
        </div>

        <div
          style={{
            display: 'flex',
            gap: 32,
            marginTop: 14,
            paddingTop: 22,
            borderTop: '1px solid rgba(255,255,255,0.09)',
            fontFamily: sans,
            fontSize: 20,
            fontWeight: 500,
            opacity: fade(f, 22, 36),
          }}
        >
          <span style={{ color: c.green }}>mDNS discovery</span>
          <span style={{ color: c.cyan }}>Auto-reconnect</span>
          <span style={{ color: c.muted }}>Bundled adb</span>
        </div>
      </div>

      <div
        style={{
          position: 'absolute',
          right: 210,
          top: (1080 - h) / 2,
          opacity: Math.min(1, enter * 1.4),
          transform: `translateY(${(1 - enter) * 22}px) scale(${0.975 + enter * 0.025})`,
        }}
      >
        <AppWindow width={w} height={h} radius={20} border={false}>
          <Clip src="02-pair" from={0.5} rate={0.9} width={w} height={h} />
        </AppWindow>
      </div>
    </AbsoluteFill>
  )
}

/** Scene 5: Twin 1.3.1 Mirror Capture showcase (real 2x Retina interactive capture bar & popovers). */
const CaptureScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const enter = spring({ frame: f, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, CAPTURE - 12, CAPTURE)

  const w = 668
  const h = 856
  // Highlight which beat is active as the capture video plays
  const step = f < 92 ? 0 : f < 196 ? 1 : 2

  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <div
        style={{
          position: 'absolute',
          left: 130,
          top: 0,
          bottom: 0,
          width: 780,
          display: 'flex',
          flexDirection: 'column',
          justifyContent: 'center',
          gap: 24,
        }}
      >
        <Words
          text="Shoot, record, and trim in place."
          size={60}
          weight={700}
          at={4}
          stagger={2}
          tracking={-0.035}
          gradient
        />

        <div
          style={{
            fontFamily: sans,
            fontSize: 25,
            lineHeight: 1.5,
            color: c.muted,
            maxWidth: 700,
            opacity: fade(f, 14, 28),
            transform: `translateY(${(1 - fade(f, 14, 28)) * 10}px)`,
          }}
        >
          Hover below the phones for the glass capture bar. Snap phone-resolution PNGs, record 60 fps H.264 video with touch dots, or trim right in place.
        </div>

        <div style={{ display: 'flex', flexDirection: 'column', gap: 18, marginTop: 14, opacity: fade(f, 24, 38) }}>
          {[
            {
              title: 'Target both phones or one',
              sub: 'Concentric outer ring frames your pick and stays out of every recording.',
              active: step === 0,
              color: c.cyan,
            },
            {
              title: 'Shot ⌘S and 60 fps Record ⌘R',
              sub: 'Sharp PNGs and H.264 MP4s with live touch dots and inline trim.',
              active: step === 1,
              color: c.green,
            },
            {
              title: 'Recent captures and settings popovers',
              sub: 'Drag thumbnails straight into PRs or Slack, Copy, Show, or Trim.',
              active: step === 2,
              color: c.cyan,
            },
          ].map((item, idx) => (
            <div
              key={idx}
              style={{
                borderLeft: `3px solid ${item.active ? item.color : 'rgba(255,255,255,0.16)'}`,
                paddingLeft: 18,
                opacity: item.active ? 1 : 0.62,
              }}
            >
              <div style={{ fontFamily: sans, fontSize: 21, fontWeight: 600, color: c.text }}>{item.title}</div>
              <div style={{ fontFamily: sans, fontSize: 17, color: c.muted, marginTop: 4, lineHeight: 1.45 }}>{item.sub}</div>
            </div>
          ))}
        </div>
      </div>

      {/* Exact 1:1 native scale Twin Capture bar + phones + glass popovers */}
      <div
        style={{
          position: 'absolute',
          right: 120,
          top: (1080 - h) / 2,
          opacity: Math.min(1, enter * 1.4),
          transform: `translateY(${(1 - enter) * 20}px)`,
        }}
      >
        <AppWindow width={w} height={h} radius={20} border={false}>
          <Clip src="04-capture" from={0.2} rate={2.28} width={w} height={h} />
        </AppWindow>
      </div>
    </AbsoluteFill>
  )
}

/** Scene 6: Razor-sharp vector CLI terminal showing twin shot, twin record, and twin iphone ui. */
const CliScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const termIn = spring({ frame: f - 6, fps, config: { damping: 24, mass: 0.9 } })
  const out = fade(f, CLI - 12, CLI)

  const cmd1 = 'twin shot both'
  const cmd2 = 'twin record start && sleep 6 && twin record stop'
  const cmd3 = 'twin iphone ui --json | head -n 3'

  const out1 = fade(f, 40, 48)
  const line2 = fade(f, 70, 76)
  const out2 = fade(f, 126, 134)
  const line3 = fade(f, 158, 164)
  const out3 = fade(f, 204, 214)

  return (
    <AbsoluteFill
      style={{
        alignItems: 'center',
        justifyContent: 'center',
        flexDirection: 'column',
        gap: 36,
        opacity: 1 - out,
        transform: `translateY(${out * -12}px)`,
      }}
    >
      <div style={{ maxWidth: 1180, textAlign: 'center' }}>
        <Words
          text="Scriptable CLI for AI agents."
          size={58}
          weight={700}
          align="center"
          gradient
          stagger={2}
          at={2}
          tracking={-0.035}
        />
      </div>

      <div
        style={{
          width: 1140,
          borderRadius: 16,
          overflow: 'hidden',
          background: c.surface,
          border: '1px solid rgba(255,255,255,0.09)',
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
            padding: '28px 34px 34px',
            fontFamily: mono,
            fontSize: 21,
            lineHeight: 1.65,
            display: 'flex',
            flexDirection: 'column',
            gap: 8,
            minHeight: 332,
          }}
        >
          <div style={{ display: 'flex', gap: 14 }}>
            <span style={{ color: c.green }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text={cmd1} at={14} dur={22} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.cyan, opacity: out1, transform: `translateY(${(1 - out1) * 5}px)` }}>
            ~/Downloads/qa/2026-12-03/18.04.12 both.png
          </div>

          <div style={{ height: 8 }} />

          <div style={{ display: 'flex', gap: 14, opacity: line2 }}>
            <span style={{ color: c.green }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text={cmd2} at={74} dur={46} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.cyan, opacity: out2, transform: `translateY(${(1 - out2) * 5}px)` }}>
            ~/Downloads/qa/2026-12-03/18.04.19 both.mp4
          </div>

          <div style={{ height: 8 }} />

          <div style={{ display: 'flex', gap: 14, opacity: line3 }}>
            <span style={{ color: c.cyan }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text={cmd3} at={162} dur={36} color={c.cyan} />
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
              fontSize: 18,
            }}
          >
            <span>
              {'[{ '}
              <span style={{ color: c.green }}>&quot;role&quot;</span>: <span style={{ color: c.text }}>&quot;Button&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;label&quot;</span>: <span style={{ color: c.text }}>&quot;Send&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;id&quot;</span>: <span style={{ color: c.text }}>&quot;send_btn&quot;</span>
              {' },'}
            </span>
            <span>
              {' { '}
              <span style={{ color: c.green }}>&quot;role&quot;</span>: <span style={{ color: c.text }}>&quot;Button&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;label&quot;</span>: <span style={{ color: c.text }}>&quot;Receive&quot;</span>,{' '}
              <span style={{ color: c.green }}>&quot;id&quot;</span>: <span style={{ color: c.text }}>&quot;recv_btn&quot;</span>
              {' }]'}
            </span>
          </div>
        </div>
      </div>

      <div style={{ display: 'flex', gap: 38, fontFamily: sans, fontSize: 19, color: c.muted, opacity: fade(f, 24, 38) }}>
        <span>Captures over local socket</span>
        <span>VoiceOver UI tree over USB</span>
        <span>Linux CLI for Android</span>
      </div>
    </AbsoluteFill>
  )
}

/** Scene 7: Clean, confident outro with scannable repo QR code and repository URL underneath. */
const OutroScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const s = spring({ frame: f, fps, config: { damping: 24, mass: 0.85 } })
  const qrIn = spring({ frame: f - 14, fps, config: { damping: 24, mass: 0.9 } })
  return (
    <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center', flexDirection: 'column', gap: 24 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 30, opacity: s, transform: `translateY(${(1 - s) * 16}px)` }}>
        <Logo size={104} draw={interpolate(f, [0, 30], [0, 1], { extrapolateRight: 'clamp' })} glow={24} />
        <div style={{ fontFamily: sans, fontWeight: 800, fontSize: 108, letterSpacing: '-0.045em', lineHeight: 1 }}>
          <Glint a={16} b={62}>Twin</Glint>
        </div>
      </div>

      <Words
        text="Android and iPhone, driven from your Mac."
        size={36}
        weight={500}
        color={c.muted}
        align="center"
        at={10}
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
          opacity: fade(f, 32, 46),
        }}
      >
        <span>ovitrif.com/apps/twin</span>
        <span>Apple silicon</span>
        <span>macOS</span>
        <span>CLI</span>
        <span>MIT</span>
      </div>
    </AbsoluteFill>
  )
}

const CUES: Cue[] = checkCues(
  [
    { id: 'launch-hook', at: AT.hook + 10 },
    { id: 'launch-brand', at: AT.brand + 10 },
    { id: 'launch-menubar', at: AT.menubar + 10 },
    { id: 'launch-pair', at: AT.pair + 10 },
    { id: 'launch-capture', at: AT.capture + 10 },
    { id: 'launch-cli', at: AT.cli + 10 },
    { id: 'launch-outro', at: AT.outro + 12 },
  ],
  LAUNCH_FRAMES,
)

const HITS: Hit[] = [
  { name: 'tick', at: AT.hook + 38, volume: 0.22 },
  { name: 'tick', at: AT.hook + 54, volume: 0.22 },
  { name: 'shimmer', at: AT.brand + 10, volume: 0.34 },
  { name: 'whoosh', at: AT.menubar - 4, volume: 0.26 },
  { name: 'whoosh', at: AT.pair - 4, volume: 0.26 },
  { name: 'whoosh', at: AT.capture - 4, volume: 0.26 },
  { name: 'shutter', at: AT.capture + 92, volume: 0.34 },
  { name: 'whoosh', at: AT.cli - 4, volume: 0.26 },
  { name: 'tick', at: AT.cli + 40, volume: 0.2 },
  { name: 'tick', at: AT.cli + 126, volume: 0.2 },
  { name: 'shimmer', at: AT.outro + 8, volume: 0.34 },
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
    <Sequence from={AT.brand} durationInFrames={BRAND}>
      <BrandScene />
    </Sequence>
    <Sequence from={AT.menubar} durationInFrames={MENUBAR}>
      <MenuBarScene />
    </Sequence>
    <Sequence from={AT.pair} durationInFrames={PAIR}>
      <PairScene />
    </Sequence>
    <Sequence from={AT.capture} durationInFrames={CAPTURE}>
      <CaptureScene />
    </Sequence>
    <Sequence from={AT.cli} durationInFrames={CLI}>
      <CliScene />
    </Sequence>
    <Sequence from={AT.outro} durationInFrames={OUTRO}>
      <OutroScene />
    </Sequence>
    <Music src="audio/launch-music.wav" cues={CUES} base={0.52} under={0.2} total={LAUNCH_FRAMES} fadeOut={36} />
    <Sfx hits={HITS} />
    <Voice cues={CUES} />
  </AbsoluteFill>
)
