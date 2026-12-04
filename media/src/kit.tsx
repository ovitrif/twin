import React, { useLayoutEffect, useRef } from 'react'
import { AbsoluteFill, OffthreadVideo, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from 'remotion'
import { FPS, c, mono, sans } from './theme'

export type BgVariant = 'website' | 'smoke' | 'nebula'
export type BarVariant = 'hover-switch' | 'android-only'

export const ease = (t: number) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2)

export const fade = (f: number, a: number, b: number, from = 0, to = 1) =>
  interpolate(f, [a, b], [from, to], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })

// Deterministic 2D value noise + 5-octave domain-warped fBm (ported directly from ovitrif.com/apps/twin/ #shader)
const fract = (x: number) => x - Math.floor(x)
const hash2 = (x: number, y: number) => fract(Math.sin(x * 127.1 + y * 311.7) * 43758.5453123)
const smoothstep = (e0: number, e1: number, x: number) => {
  const t = Math.max(0, Math.min(1, (x - e0) / (e1 - e0)))
  return t * t * (3 - 2 * t)
}
const noise2 = (px: number, py: number) => {
  const ix = Math.floor(px)
  const iy = Math.floor(py)
  const fx = px - ix
  const fy = py - iy
  const ux = fx * fx * (3 - 2 * fx)
  const uy = fy * fy * (3 - 2 * fy)
  const a = hash2(ix, iy)
  const b = hash2(ix + 1, iy)
  const c0 = hash2(ix, iy + 1)
  const d = hash2(ix + 1, iy + 1)
  return a + (b - a) * ux + (c0 - a) * uy + (a - b - c0 + d) * ux * uy
}
const fbm = (px: number, py: number) => {
  let v = 0
  let a = 0.5
  let x = px
  let y = py
  for (let i = 0; i < 5; i++) {
    v += a * noise2(x, y)
    x *= 2.03
    y *= 2.03
    a *= 0.5
  }
  return v
}

/**
 * Colored organic domain-warped fBm cloud backdrop ported 1:1 from ovitrif.com/apps/twin/'s WebGL #shader:
 * Twin green (#3ddc84) and cyan (#5ec8f0) clouds floating over deep #131315 obsidian pockets (zero gray mist).
 */
export const Backdrop: React.FC<{ glow?: number; variant?: BgVariant }> = ({ variant = 'website' }) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const canvasRef = useRef<HTMLCanvasElement | null>(null)

  useLayoutEffect(() => {
    const cv = canvasRef.current
    if (!cv) return
    const ctx = cv.getContext('2d')
    if (!ctx) return
    const w = cv.width
    const h = cv.height
    const img = ctx.createImageData(w, h)
    const data = img.data

    const sec = f / fps
    const t = 12.0 * 0.045 + sec * 0.022
    const aspect = w / h

    // Exact Twin website #shader look: deep ink-black left/top pockets + rich emerald-green & cyan clouds on right/center-right.
    const cfg =
      variant === 'nebula'
        ? { greenAmp: 0.62, cyanAmp: 0.50, grain: 0.8 }
        : { greenAmp: 0.56, cyanAmp: 0.44, grain: 0.7 }

    // Exact positions from ovitrif.com/apps/twin/ #shader (converted from WebGL bottom-up uv to canvas top-down uv)
    const ax = 0.68 + 0.05 * Math.sin(t * 2.6)
    const ay = 0.52 - 0.05 * Math.cos(t * 2.0)
    const bx = 0.86 + 0.05 * Math.cos(t * 2.2)
    const by = 0.76 - 0.05 * Math.sin(t * 2.8)

    let p = 0
    for (let y = 0; y < h; y++) {
      const uvY = y / h
      for (let x = 0; x < w; x++) {
        const uvX = x / w
        const qx = uvX * aspect
        const qy = 1.0 - uvY

        const wx = fbm(qx * 1.4 + t, qy * 1.4 + t)
        const wy = fbm(qx * 1.4 - t + 3.7, qy * 1.4 - t + 3.7)
        const field = fbm(qx * 1.8 + wx * 1.6 + t * 0.7, qy * 1.8 + wy * 1.6 - t * 0.4)

        // Sculpted contrast curve keeps dark regions truly deep #111113 while clouds bloom rich emerald & cyan
        const glowA = Math.pow(smoothstep(0.64, 0.0, Math.hypot(uvX - ax, uvY - ay)), 1.25)
        const glowB = Math.pow(smoothstep(0.56, 0.0, Math.hypot(uvX - bx, uvY - by)), 1.25)

        const fA = 0.25 + 0.75 * smoothstep(0.18, 0.82, field)
        const fB = 0.22 + 0.78 * smoothstep(0.18, 0.82, field)

        // Exact website shader RGBs: emerald green (0.24, 0.86, 0.52) & cyan (0.37, 0.78, 0.94) over deep #111113 (17, 17, 19)
        const gCloud = glowA * fA * cfg.greenAmp
        const cCloud = glowB * fB * cfg.cyanAmp

        const dither = (hash2(x * 1.13, y * 1.37) - 0.5) * cfg.grain

        const r = 17 + 61.2 * gCloud + 94.35 * cCloud + dither
        const g = 17 + 219.3 * gCloud + 198.9 * cCloud + dither
        const b = 19 + 132.6 * gCloud + 239.7 * cCloud + dither

        data[p++] = r < 0 ? 0 : r > 255 ? 255 : r
        data[p++] = g < 0 ? 0 : g > 255 ? 255 : g
        data[p++] = b < 0 ? 0 : b > 255 ? 255 : b
        data[p++] = 255
      }
    }
    ctx.putImageData(img, 0, 0)
  }, [f, fps, variant])

  return (
    <AbsoluteFill style={{ background: c.bg, overflow: 'hidden' }}>
      <canvas
        ref={canvasRef}
        width={480}
        height={270}
        style={{
          width: '100%',
          height: '100%',
          display: 'block',
          imageRendering: 'auto',
        }}
      />
    </AbsoluteFill>
  )
}

/** Twin's official Cast mark (cyan top frame + green signal arcs) with animated draw. */
export const Logo: React.FC<{ size?: number; draw?: number; glow?: number; plate?: boolean }> = ({
  size = 96,
  draw = 1,
  glow = 0,
  plate = true,
}) => {
  const frameLen = 58
  const arc1Len = 14
  const arc2Len = 6
  const d1 = interpolate(draw, [0, 0.72], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })
  const d2 = interpolate(draw, [0.35, 0.9], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })
  const d3 = interpolate(draw, [0.55, 1.0], [0, 1], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' })

  const svg = (
    <svg
      width={plate ? size * 0.62 : size}
      height={plate ? size * 0.62 : size}
      viewBox="0 0 24 24"
      fill="none"
      strokeWidth={2.4}
      strokeLinecap="round"
      strokeLinejoin="round"
      style={{
        filter: glow ? `drop-shadow(0 0 ${Math.min(glow, 12)}px rgba(61,220,132,0.28))` : undefined,
      }}
    >
      <path
        d="M3 8V6.5A1.5 1.5 0 0 1 4.5 5H17a4 4 0 0 1 4 4v6.5A3.5 3.5 0 0 1 17.5 19H14"
        stroke={c.cyan}
        strokeDasharray={frameLen}
        strokeDashoffset={frameLen * (1 - d1)}
      />
      <path
        d="M3 12.5c3.6 0 6.5 2.9 6.5 6.5"
        stroke={c.green}
        strokeDasharray={arc1Len}
        strokeDashoffset={arc1Len * (1 - d2)}
      />
      <path
        d="M3 16.5c1.4 0 2.5 1.1 2.5 2.5"
        stroke={c.green}
        strokeDasharray={arc2Len}
        strokeDashoffset={arc2Len * (1 - d3)}
      />
    </svg>
  )

  if (!plate) return svg
  return (
    <div
      style={{
        width: size,
        height: size,
        borderRadius: size * 0.24,
        background: c.surface,
        border: '1px solid rgba(255,255,255,0.09)',
        boxShadow: 'inset 0 1px 0 rgba(225,230,245,0.22)',
        display: 'grid',
        placeItems: 'center',
      }}
    >
      {svg}
    </div>
  )
}

/**
 * Exact replica of Twin's real floating mirror title bar from apple/Sources/MirrorUI/WindowStyler.swift:
 * - height: 28px, gap above phone: 6px, continuous corner radius: 9px
 * - width capped to the single hovered phone's width (never spanning both phones)
 * - 12px traffic lights at x=10 with 8px spacing (#ff5e57, #ffbd2e, #29c740)
 * - centered 13px secondary-label title ("Pixel 10 Pro" or "iPhone")
 * - native dark hudWindow frosted bar, hasShadow = false
 */
export const MirrorTitleBar: React.FC<{
  width: number
  left?: number
  title: string
  opacity?: number
  yOffset?: number
}> = ({ width, left = 0, title, opacity = 1, yOffset = 0 }) => (
  <div
    style={{
      position: 'absolute',
      top: -34, // titleBarHeight (28) + barGap (6)
      left,
      width,
      height: 28,
      borderRadius: 9,
      background: 'rgba(42, 42, 46, 0.88)',
      backdropFilter: 'blur(20px)',
      WebkitBackdropFilter: 'blur(20px)',
      border: '1px solid rgba(255,255,255,0.14)',
      boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.10)',
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'center',
      opacity,
      transform: `translateY(${yOffset}px)`,
      boxSizing: 'border-box',
    }}
  >
    <div style={{ position: 'absolute', left: 10, top: 7, display: 'flex', gap: 8 }}>
      <span style={{ width: 12, height: 12, borderRadius: 6, background: '#ff5e57' }} />
      <span style={{ width: 12, height: 12, borderRadius: 6, background: '#ffbd2e' }} />
      <span style={{ width: 12, height: 12, borderRadius: 6, background: '#29c740' }} />
    </div>
    <span
      style={{
        fontFamily: sans,
        fontSize: 13,
        fontWeight: 600,
        color: 'rgba(255, 255, 255, 0.78)',
        padding: '0 70px',
        whiteSpace: 'nowrap',
        overflow: 'hidden',
        textOverflow: 'ellipsis',
        letterSpacing: '-0.005em',
      }}
    >
      {title}
    </span>
  </div>
)

/** Crisp macOS arrow cursor for showing which phone is hovered when demonstrating the real title bar. */
export const MacCursor: React.FC<{ x: number; y: number; opacity?: number }> = ({ x, y, opacity = 1 }) => (
  <svg
    width={24}
    height={24}
    viewBox="0 0 24 24"
    style={{
      position: 'absolute',
      left: x,
      top: y,
      opacity,
      pointerEvents: 'none',
      filter: 'drop-shadow(0 2px 3px rgba(0,0,0,0.45))',
      zIndex: 30,
    }}
  >
    <path
      d="M5 3.2L5 18.6L8.9 14.9L11.7 20.6L14.2 19.4L11.4 13.7L16.8 13.7L5 3.2Z"
      fill="#111113"
      stroke="#ffffff"
      strokeWidth={1.6}
      strokeLinejoin="round"
    />
  </svg>
)

/**
 * Website-signature two-tone headline: crisp pure-white lead line(s) paired with a single continuous
 * oblique green-to-cyan gradient punchline (exact match to ovitrif.com/apps/twin/ hero h1).
 */
export const HeroTitle: React.FC<{
  lead: string
  accent: string
  size?: number
  align?: 'left' | 'center'
  at?: number
  lineHeight?: number
}> = ({ lead, accent, size = 68, align = 'left', at = 0, lineHeight = 1.03 }) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
  const p1 = spring({ frame: f - at, fps, config: { damping: 24, mass: 0.78, stiffness: 155 } })
  const p2 = spring({ frame: f - (at + 5), fps, config: { damping: 24, mass: 0.78, stiffness: 155 } })
  return (
    <div
      style={{
        fontFamily: sans,
        fontSize: size,
        fontWeight: 800,
        letterSpacing: '-0.04em',
        lineHeight,
        textAlign: align,
        display: 'flex',
        flexDirection: 'column',
        alignItems: align === 'center' ? 'center' : 'flex-start',
      }}
    >
      <div
        style={{
          color: '#ffffff',
          textShadow: '0 6px 24px rgba(0, 0, 0, 0.55)',
          opacity: Math.min(1, p1 * 1.4),
          transform: `translateY(${(1 - p1) * 18}px)`,
        }}
      >
        {lead}
      </div>
      <div
        style={{
          opacity: Math.min(1, p2 * 1.4),
          transform: `translateY(${(1 - p2) * 18}px)`,
        }}
      >
        <span
          style={{
            display: 'inline-block',
            paddingBottom: '0.08em',
            backgroundImage: c.headingGradient,
            WebkitBackgroundClip: 'text',
            backgroundClip: 'text',
            color: 'transparent',
            filter: 'drop-shadow(0 8px 22px rgba(0, 0, 0, 0.62)) drop-shadow(0 0 28px rgba(61, 220, 132, 0.24))',
          }}
        >
          {accent}
        </span>
      </div>
    </div>
  )
}

/** Word-by-word editorial headline with website mint->green->cyan gradient support. */
export const Words: React.FC<{
  text: string
  size?: number
  weight?: number
  color?: string
  align?: 'left' | 'center'
  at?: number
  stagger?: number
  tracking?: number
  accent?: Record<string, string>
  gradient?: boolean
  lineHeight?: number
}> = ({
  text,
  size = 56,
  weight = 700,
  color = c.text,
  align = 'left',
  at = 0,
  stagger = 2,
  tracking = -0.03,
  accent = {},
  gradient = false,
  lineHeight = 1.08,
}) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()

  // Apply ONE continuous oblique gradient across the entire heading text element (never restarted per word).
  if (gradient && Object.keys(accent).length === 0) {
    const p = spring({ frame: f - at, fps, config: { damping: 24, mass: 0.78, stiffness: 150 } })
    return (
      <div
        style={{
          textAlign: align,
          opacity: Math.min(1, p * 1.4),
          transform: `translateY(${(1 - p) * 18}px)`,
        }}
      >
        <span
          style={{
            display: 'inline-block',
            fontFamily: sans,
            fontSize: size,
            fontWeight: weight,
            letterSpacing: `${tracking}em`,
            lineHeight,
            paddingBottom: '0.08em',
            backgroundImage: c.headingGradient,
            WebkitBackgroundClip: 'text',
            backgroundClip: 'text',
            color: 'transparent',
            filter: 'drop-shadow(0 8px 22px rgba(0, 0, 0, 0.62)) drop-shadow(0 0 28px rgba(61, 220, 132, 0.24))',
          }}
        >
          {text}
        </span>
      </div>
    )
  }

  const words = text.split(' ')
  return (
    <div
      style={{
        fontFamily: sans,
        fontSize: size,
        fontWeight: weight,
        letterSpacing: `${tracking}em`,
        lineHeight,
        color,
        display: 'flex',
        flexWrap: 'wrap',
        justifyContent: align === 'center' ? 'center' : 'flex-start',
        columnGap: '0.26em',
        rowGap: '0.04em',
      }}
    >
      {words.map((word, i) => {
        const clean = word.replace(/[.,!?]/g, '')
        const p = spring({ frame: f - (at + i * stagger), fps, config: { damping: 24, mass: 0.75, stiffness: 160 } })
        const col = accent[clean] ?? accent[clean.toLowerCase()] ?? color
        return (
          <span
            key={i}
            style={{
              display: 'inline-block',
              paddingBottom: '0.06em',
              color: col,
              opacity: Math.min(1, p * 1.4),
              transform: `translateY(${(1 - p) * 18}px)`,
            }}
          >
            {word}
          </span>
        )
      })}
    </div>
  )
}

/** Website mint->green->cyan gradient wordmark with a crisp light glint sweep (matches ovitrif.com/apps/twin/ h1 span). */
export const Glint: React.FC<{ children: React.ReactNode; a?: number; b?: number }> = ({ children, a = 18, b = 64 }) => {
  const f = useCurrentFrame()
  const pos = interpolate(f, [a, b], [-35, 145], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
  return (
    <span
      style={{
        display: 'inline-block',
        paddingBottom: '0.06em',
        backgroundImage: `linear-gradient(105deg, transparent ${pos - 16}%, rgba(255,255,255,0.82) ${pos}%, transparent ${pos + 16}%), ${c.headingGradient}`,
        WebkitBackgroundClip: 'text',
        backgroundClip: 'text',
        color: 'transparent',
        filter: 'drop-shadow(0 10px 28px rgba(0, 0, 0, 0.64)) drop-shadow(0 0 32px rgba(61, 220, 132, 0.24))',
      }}
    >
      {children}
    </span>
  )
}

/** Native macOS traffic lights for terminal frames. */
export const Lights: React.FC<{ cy?: number }> = ({ cy = 20 }) => (
  <div style={{ position: 'absolute', left: 16, top: cy - 6, display: 'flex', gap: 8 }}>
    <span style={{ width: 12, height: 12, borderRadius: 6, background: '#ff5f57' }} />
    <span style={{ width: 12, height: 12, borderRadius: 6, background: '#febc2e' }} />
    <span style={{ width: 12, height: 12, borderRadius: 6, background: '#28c840' }} />
  </div>
)

/**
 * Authentic macOS menu bar strip matching ovitrif.com/apps/twin/:
 * fades softly from the left, with Twin's tray icon positioned at exact `trayX` directly above the popover beak.
 */
export const MacMenuBar: React.FC<{ highlightTray?: boolean; trayX?: number }> = ({ highlightTray = true, trayX }) => (
  <div
    style={{
      position: 'absolute',
      left: 0,
      right: 0,
      top: 0,
      height: 36,
      background: 'rgba(28, 28, 31, 0.88)',
      borderBottom: '1px solid rgba(255,255,255,0.09)',
      display: 'flex',
      alignItems: 'center',
      fontFamily: sans,
      fontSize: 13.5,
      color: 'rgba(242,243,245,0.86)',
      zIndex: 40,
    }}
  >
    {/* Twin tray icon placed directly over the popover beak when trayX is given */}
    <div
      style={{
        position: 'absolute',
        left: trayX !== undefined ? trayX - 18 : undefined,
        right: trayX === undefined ? 112 : undefined,
        top: 5,
        display: 'flex',
        alignItems: 'center',
        gap: 16,
      }}
    >
      <div
        style={{
          display: 'grid',
          placeItems: 'center',
          width: 36,
          height: 25,
          borderRadius: 6,
          background: highlightTray ? 'rgba(255,255,255,0.18)' : 'transparent',
          border: highlightTray ? '1px solid rgba(255,255,255,0.16)' : 'none',
        }}
      >
        <Logo size={17} plate={false} />
      </div>
      {trayX !== undefined && (
        <>
          {/* Subtle macOS status icons to the right of Twin, just like a real menu bar */}
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="rgba(242,243,245,0.78)" strokeWidth="2.1" strokeLinecap="round" strokeLinejoin="round">
            <path d="M5 12.55a11 11 0 0 1 14.08 0" />
            <path d="M8.53 16.11a6 6 0 0 1 6.95 0" />
            <circle cx="12" cy="19.5" r="1" fill="rgba(242,243,245,0.78)" />
          </svg>
          <span style={{ fontWeight: 500, color: 'rgba(242,243,245,0.82)', whiteSpace: 'nowrap' }}>Thu 18:04</span>
        </>
      )}
    </div>
    {trayX === undefined && (
      <span style={{ position: 'absolute', right: 22, fontWeight: 500, color: 'rgba(242,243,245,0.82)' }}>Thu 18:04</span>
    )}
  </div>
)

/**
 * Floating UI container with crisp specular edges and tight contact separation — never huge
 * blurry dark drop-shadows that create banded halos in 8-bit H.264 video.
 */
export const AppWindow: React.FC<{
  width: number
  height: number
  radius?: number
  border?: boolean
  children: React.ReactNode
}> = ({ width, height, radius = 16, border = true, children }) => (
  <div
    style={{
      width,
      height,
      borderRadius: border ? radius : 0,
      overflow: border ? 'hidden' : 'visible',
      position: 'relative',
      background: 'transparent',
      border: border ? '1px solid rgba(255,255,255,0.12)' : 'none',
      boxShadow: border ? '0 8px 20px rgba(0,0,0,0.45)' : 'none',
    }}
  >
    {children}
  </div>
)

/** True alpha-transparent VP9 WebM clip player from public/footage/<src>.webm. */
export const Clip: React.FC<{
  src: string
  from?: number
  rate?: number
  width: number
  height: number
}> = ({ src, from = 0, rate = 1, width, height }) => (
  <OffthreadVideo
    src={staticFile(`footage/${src}.webm`)}
    transparent
    trimBefore={Math.round(from * FPS)}
    playbackRate={rate}
    muted
    style={{
      width,
      height,
      display: 'block',
      objectFit: 'contain',
    }}
  />
)

/** Animated typing text for terminal scenes. */
export const Typed: React.FC<{ text: string; at: number; dur: number; color?: string }> = ({
  text,
  at,
  dur,
  color = c.green,
}) => {
  const f = useCurrentFrame()
  const n = Math.floor(interpolate(f, [at, at + dur], [0, text.length], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp' }))
  const caret = f >= at && f <= at + dur + 10 && Math.floor(f / 8) % 2 === 0
  return (
    <>
      {text.slice(0, n)}
      {caret && (
        <span
          style={{
            display: 'inline-block',
            width: 10,
            height: 22,
            background: color,
            verticalAlign: '-3px',
            marginLeft: 3,
          }}
        />
      )}
    </>
  )
}

/** Subtle animated touch ripple on a mirrored phone screen. */
export const TouchDot: React.FC<{ x: number; y: number; at: number; dur?: number }> = ({ x, y, at, dur = 26 }) => {
  const f = useCurrentFrame()
  if (f < at || f > at + dur) return null
  const p = (f - at) / dur
  const scale = interpolate(p, [0, 0.25, 1], [0.55, 1.0, 1.25])
  const opacity = interpolate(p, [0, 0.15, 0.72, 1], [0, 0.95, 0.85, 0])
  return (
    <div
      style={{
        position: 'absolute',
        left: x - 18,
        top: y - 18,
        width: 36,
        height: 36,
        borderRadius: 18,
        background: 'rgba(255,255,255,0.28)',
        border: '2px solid rgba(255,255,255,0.9)',
        boxShadow: '0 4px 16px rgba(0,0,0,0.45)',
        transform: `scale(${scale})`,
        opacity,
        pointerEvents: 'none',
      }}
    />
  )
}

export const Kbd: React.FC<{ children: React.ReactNode }> = ({ children }) => (
  <span
    style={{
      fontFamily: mono,
      fontSize: 16,
      fontWeight: 500,
      padding: '3px 9px',
      borderRadius: 7,
      background: 'rgba(255,255,255,0.08)',
      border: '1px solid rgba(255,255,255,0.14)',
      color: c.text,
    }}
  >
    {children}
  </span>
)
