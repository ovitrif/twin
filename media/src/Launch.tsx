import React from 'react'
import { AbsoluteFill, Img, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from 'remotion'
import { AppWindow, Backdrop, Clip, Glint, Kbd, Lights, Logo, MacMenuBar, TouchDot, Typed, Words, ease, fade } from './kit'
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

/** Scene 1: Live side-by-side Android + iPhone hook with floating title bar and touch ripples. */
const HookScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const phonesIn = spring({ frame: f + 6, fps, config: { damping: 22, mass: 0.9 } })
  const out = fade(f, HOOK - 14, HOOK)
  const barVis = fade(f, 70, 86) * (1 - fade(f, 134, 148))
  const driftX = interpolate(f, [74, 126], [0, 14], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
  const driftY = interpolate(f, [74, 126], [0, -8], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })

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
          accent={{ Android: c.green, iPhone: c.cyan }}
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
          Live touch, keyboard, and shared clipboard at 60+ fps. Nothing installed on either phone.
        </div>

        <div
          style={{
            display: 'flex',
            gap: 28,
            marginTop: 10,
            paddingTop: 22,
            borderTop: '1px solid rgba(255,255,255,0.09)',
            fontFamily: sans,
            fontSize: 19,
            fontWeight: 500,
            color: c.muted,
            opacity: fade(f, 26, 40),
          }}
        >
          <span style={{ color: c.green }}>Apple silicon</span>
          <span style={{ color: c.cyan }}>USB and Wi-Fi</span>
          <span>Open source</span>
        </div>
      </div>

      {/* Live side-by-side phones floating cleanly on the right */}
      <div
        style={{
          position: 'absolute',
          right: 120,
          top: 174,
          opacity: Math.min(1, phonesIn * 1.35),
          transform: `translate(${driftX}px, ${(1 - phonesIn) * 28 + driftY}px) scale(${0.96 + phonesIn * 0.04})`,
        }}
      >
        {/* Subtle Twin title bar appearing when holding ⌘ */}
        <div
          style={{
            position: 'absolute',
            top: -46,
            left: '50%',
            transform: `translateX(-50%) translateY(${(1 - barVis) * 8}px)`,
            opacity: barVis,
            display: 'flex',
            alignItems: 'center',
            gap: 14,
            padding: '7px 16px',
            borderRadius: 999,
            background: 'rgba(28, 29, 34, 0.92)',
            border: '1px solid rgba(255,255,255,0.14)',
            boxShadow: '0 12px 30px rgba(0,0,0,0.55)',
            fontFamily: sans,
            fontSize: 14,
            fontWeight: 500,
            color: c.text,
            whiteSpace: 'nowrap',
          }}
        >
          <span style={{ display: 'flex', gap: 6 }}>
            <span style={{ width: 9, height: 9, borderRadius: 5, background: '#ff5f57' }} />
            <span style={{ width: 9, height: 9, borderRadius: 5, background: '#febc2e' }} />
            <span style={{ width: 9, height: 9, borderRadius: 5, background: '#28c840' }} />
          </span>
          <span>Pixel 10 Pro and iPhone</span>
          <span style={{ color: c.dim, fontFamily: mono, fontSize: 12 }}>⌘ drag</span>
        </div>

        <div style={{ display: 'flex', gap: 18, alignItems: 'center' }}>
          <div
            style={{
              position: 'relative',
              width: 318,
              height: 710,
              borderRadius: 42,
              overflow: 'hidden',
              boxShadow: '0 34px 90px rgba(0,0,0,0.75), 0 0 0 1px rgba(255,255,255,0.14)',
            }}
          >
            <Img src={staticFile('assets/hero-android.webp')} style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
            <TouchDot x={165} y={480} at={38} />
          </div>
          <div
            style={{
              position: 'relative',
              width: 327,
              height: 710,
              borderRadius: 44,
              overflow: 'hidden',
              boxShadow: '0 34px 90px rgba(0,0,0,0.75), 0 0 0 1px rgba(255,255,255,0.14)',
            }}
          >
            <Img src={staticFile('assets/hero-iphone.webp')} style={{ width: '100%', height: '100%', objectFit: 'cover' }} />
            <TouchDot x={170} y={420} at={54} />
          </div>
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
          { title: 'Live touch and typing', sub: 'Click, drag, scroll, and type into either screen' },
          { title: 'Shared clipboard', sub: 'Paste with ⌘V and copy straight back from Android' },
          { title: 'Zero phone apps', sub: 'Uses ADB, scrcpy server, and Xcode Device Hub' },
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

  const popW = 420
  const popH = 612
  const winW = 704
  const winH = 491

  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <MacMenuBar />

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
          accent={{ menu: c.green, bar: c.cyan }}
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

      {/* Real Twin popover at TRUE 1:1 native macOS scale (420x612) */}
      <div
        style={{
          position: 'absolute',
          left: 632,
          top: 124,
          opacity: Math.min(1, popIn * 1.4),
          transform: `translateY(${(1 - popIn) * 20}px)`,
        }}
      >
        <AppWindow width={popW} height={popH} radius={18} border={false}>
          <Clip src="01-popover" from={0.1} rate={1.3} width={popW} height={popH} />
        </AppWindow>
      </div>

      {/* Real Twin detached window (860x600 scaled cleanly to 704x491) */}
      <div
        style={{
          position: 'absolute',
          left: 1106,
          top: 186,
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
          accent={{ Android: c.green, 'Wi-Fi': c.cyan }}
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
          <Clip src="02-pair" from={0.95} rate={0.95} width={w} height={h} />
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

  const w = 720
  const h = 880
  // Highlight which beat is active as the capture video plays (rate 1.75 -> ~19s covered in 11s)
  const step = f < 105 ? 0 : f < 225 ? 1 : 2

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
          accent={{ record: c.red, trim: c.cyan }}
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
          Hover below the phones for the glass capture bar. Captures read straight from Twin&apos;s own frames at phone resolution, with no macOS screen recording permission.
        </div>

        <div style={{ display: 'flex', flexDirection: 'column', gap: 18, marginTop: 14, opacity: fade(f, 24, 38) }}>
          {[
            {
              title: 'Target both phones or one',
              sub: 'Concentric outer ring frames your pick and stays out of every recording.',
              active: step === 0,
              color: c.blue,
            },
            {
              title: 'Shot ⌘S and 60 fps Record ⌘R',
              sub: 'Sharp PNGs and H.264 MP4s with live touch dots and inline trim.',
              active: step === 1,
              color: c.red,
            },
            {
              title: 'Recent captures and settings popovers',
              sub: 'Drag thumbnails straight into PRs or Slack, Copy, Show, or Trim.',
              active: step === 2,
              color: c.green,
            },
          ].map((item, idx) => (
            <div
              key={idx}
              style={{
                borderLeft: `3px solid ${item.active ? item.color : 'rgba(255,255,255,0.12)'}`,
                paddingLeft: 18,
                opacity: item.active ? 1 : 0.48,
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
          <Clip src="04-capture" from={0.2} rate={2.2} width={w} height={h} />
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

  const out1 = fade(f, 36, 44)
  const line2 = fade(f, 52, 58)
  const out2 = fade(f, 102, 110)
  const line3 = fade(f, 118, 124)
  const out3 = fade(f, 158, 168)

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
          text="Scriptable CLI for terminals and AI agents."
          size={58}
          weight={700}
          align="center"
          accent={{ CLI: c.green, agents: c.cyan }}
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
          background: '#111216',
          border: '1px solid rgba(255,255,255,0.11)',
          boxShadow: '0 40px 100px rgba(0,0,0,0.74), 0 12px 32px rgba(0,0,0,0.45)',
          opacity: Math.min(1, termIn * 1.4),
          transform: `translateY(${(1 - termIn) * 24}px) scale(${0.975 + termIn * 0.025})`,
        }}
      >
        <div
          style={{
            height: 40,
            background: 'rgba(255,255,255,0.028)',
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
              <Typed text={cmd1} at={12} dur={20} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.cyan, opacity: out1, transform: `translateY(${(1 - out1) * 5}px)` }}>
            ~/Downloads/qa/2026-12-03/18.04.12 both.png
          </div>

          <div style={{ height: 8 }} />

          <div style={{ display: 'flex', gap: 14, opacity: line2 }}>
            <span style={{ color: c.green }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text={cmd2} at={56} dur={42} color={c.green} />
            </span>
          </div>
          <div style={{ paddingLeft: 26, color: c.cyan, opacity: out2, transform: `translateY(${(1 - out2) * 5}px)` }}>
            ~/Downloads/qa/2026-12-03/18.04.19 both.mp4
          </div>

          <div style={{ height: 8 }} />

          <div style={{ display: 'flex', gap: 14, opacity: line3 }}>
            <span style={{ color: c.cyan }}>$</span>
            <span style={{ color: c.text }}>
              <Typed text={cmd3} at={122} dur={32} color={c.cyan} />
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

/** Scene 7: Clean, confident outro (zero middots!). */
const OutroScene: React.FC = () => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const s = spring({ frame: f, fps, config: { damping: 24, mass: 0.85 } })
  return (
    <AbsoluteFill style={{ alignItems: 'center', justifyContent: 'center', flexDirection: 'column', gap: 28 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 32, opacity: s, transform: `translateY(${(1 - s) * 16}px)` }}>
        <Logo size={116} draw={interpolate(f, [0, 30], [0, 1], { extrapolateRight: 'clamp' })} glow={26} />
        <div style={{ fontFamily: sans, fontWeight: 800, fontSize: 118, letterSpacing: '-0.045em', lineHeight: 1 }}>
          <Glint a={16} b={62}>Twin</Glint>
        </div>
      </div>

      <Words
        text="Android and iPhone, driven from your Mac."
        size={38}
        weight={500}
        color={c.text}
        align="center"
        at={14}
        stagger={2}
        tracking={-0.018}
        accent={{ Android: c.green, iPhone: c.cyan }}
      />

      <div
        style={{
          fontFamily: mono,
          fontSize: 28,
          color: c.text,
          marginTop: 12,
          opacity: fade(f, 26, 40),
          transform: `translateY(${(1 - fade(f, 26, 40)) * 10}px)`,
        }}
      >
        ovitrif.com/apps/twin
      </div>

      <div
        style={{
          display: 'flex',
          gap: 32,
          fontFamily: sans,
          fontSize: 20,
          color: c.dim,
          marginTop: 6,
          opacity: fade(f, 36, 50),
        }}
      >
        <span>github.com/ovitrif/twin</span>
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
  { name: 'shutter', at: AT.capture + 78, volume: 0.34 },
  { name: 'whoosh', at: AT.cli - 4, volume: 0.26 },
  { name: 'tick', at: AT.cli + 36, volume: 0.2 },
  { name: 'tick', at: AT.cli + 102, volume: 0.2 },
  { name: 'shimmer', at: AT.outro + 8, volume: 0.34 },
]

export const Launch: React.FC = () => (
  <AbsoluteFill style={{ background: c.bg }}>
    <Backdrop glow={0.95} />
    <Sequence from={AT.hook} durationInFrames={HOOK}>
      <HookScene />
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
