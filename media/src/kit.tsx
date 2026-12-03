import React from 'react'
import { AbsoluteFill, OffthreadVideo, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from 'remotion'
import { FPS, c, mono, sans } from './theme'

export const ease = (t: number) => (t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2)

export const fade = (f: number, a: number, b: number, from = 0, to = 1) =>
  interpolate(f, [a, b], [from, to], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })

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
        filter: glow ? `drop-shadow(0 0 ${glow}px rgba(61,220,132,0.38))` : undefined,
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
        background: 'linear-gradient(180deg, #252730 0%, #16181e 100%)',
        border: '1px solid rgba(255,255,255,0.12)',
        boxShadow: glow
          ? `0 18px 46px rgba(0,0,0,0.6), 0 0 ${glow * 1.4}px rgba(61,220,132,0.14), inset 0 1px 0 rgba(255,255,255,0.12)`
          : '0 14px 36px rgba(0,0,0,0.5), inset 0 1px 0 rgba(255,255,255,0.1)',
        display: 'grid',
        placeItems: 'center',
      }}
    >
      {svg}
    </div>
  )
}

/**
 * Clean deep studio ground with subtle normal-blend dithering noise (NOT overlay, which rounds
 * to 0 on dark pixels) so 8-bit H.264 video has zero gradient banding or macroblocks.
 */
export const Backdrop: React.FC<{ glow?: number }> = ({ glow = 0.9 }) => {
  const f = useCurrentFrame()
  const shift = Math.sin(f / 110) * 3
  return (
    <AbsoluteFill style={{ background: '#090a0d', overflow: 'hidden' }}>
      <div
        style={{
          position: 'absolute',
          inset: 0,
          background: `
            radial-gradient(110% 85% at ${50 + shift}% -15%, rgba(94,200,240,${0.065 * glow}), transparent 68%),
            radial-gradient(100% 80% at ${16 - shift}% 112%, rgba(61,220,132,${0.055 * glow}), transparent 66%)
          `,
        }}
      />
      {/* Normal-blend monochrome dithering floor (±2 RGB steps even on #090a0d) breaks 8-bit luma banding */}
      <AbsoluteFill style={{ opacity: 0.022, pointerEvents: 'none' }}>
        <svg width="100%" height="100%">
          <filter id="twin-dither-grain">
            <feTurbulence type="fractalNoise" baseFrequency="0.9" numOctaves="2" stitchTiles="stitch" seed={f % 17} />
            <feColorMatrix type="saturate" values="0" />
          </filter>
          <rect width="100%" height="100%" filter="url(#twin-dither-grain)" />
        </svg>
      </AbsoluteFill>
    </AbsoluteFill>
  )
}

/** Word-by-word editorial headline with optional per-word accent color. */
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
  lineHeight = 1.08,
}) => {
  const f = useCurrentFrame()
  const { fps } = useVideoConfig()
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
        rowGap: '0.06em',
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

/** Subtle light sweep across the Twin wordmark. */
export const Glint: React.FC<{ children: React.ReactNode; a?: number; b?: number }> = ({ children, a = 18, b = 64 }) => {
  const f = useCurrentFrame()
  const pos = interpolate(f, [a, b], [-30, 140], { extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease })
  return (
    <span
      style={{
        backgroundImage: `linear-gradient(108deg, ${c.text} ${pos - 22}%, #ffffff ${pos}%, ${c.text} ${pos + 22}%)`,
        WebkitBackgroundClip: 'text',
        backgroundClip: 'text',
        color: 'transparent',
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

/** Authentic macOS top menu bar with Twin's Cast icon highlighted in the tray. */
export const MacMenuBar: React.FC<{ highlightTray?: boolean }> = ({ highlightTray = true }) => (
  <div
    style={{
      position: 'absolute',
      left: 0,
      right: 0,
      top: 0,
      height: 36,
      background: 'rgba(18, 19, 22, 0.88)',
      borderBottom: '1px solid rgba(255,255,255,0.08)',
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'space-between',
      padding: '0 22px',
      fontFamily: sans,
      fontSize: 14,
      color: 'rgba(242,243,245,0.86)',
      zIndex: 40,
    }}
  >
    <div style={{ display: 'flex', alignItems: 'center', gap: 22 }}>
      <span style={{ fontWeight: 700, color: c.text }}>Twin</span>
      <span style={{ color: c.muted }}>Devices</span>
      <span style={{ color: c.muted }}>Capture</span>
      <span style={{ color: c.muted }}>Window</span>
    </div>
    <div style={{ display: 'flex', alignItems: 'center', gap: 18 }}>
      <div
        style={{
          display: 'grid',
          placeItems: 'center',
          width: 34,
          height: 24,
          borderRadius: 6,
          background: highlightTray ? 'rgba(255,255,255,0.14)' : 'transparent',
          border: highlightTray ? '1px solid rgba(255,255,255,0.18)' : 'none',
        }}
      >
        <Logo size={17} plate={false} />
      </div>
      <span style={{ fontFamily: sans, fontSize: 13.5, fontWeight: 500, color: 'rgba(242,243,245,0.82)' }}>Thu 18:04</span>
    </div>
  </div>
)

/**
 * Floating UI container: when `border` is true (e.g., detached macOS window), wraps with a crisp
 * hairline edge; when `border` is false (alpha silhouettes like the menu bar popover & Capture bar),
 * lets the true alpha silhouette cast its own drop-shadow with zero rectangular box.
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
      border: border ? '1px solid rgba(255,255,255,0.11)' : 'none',
      boxShadow: border ? '0 32px 84px rgba(0,0,0,0.72), 0 10px 28px rgba(0,0,0,0.45)' : 'none',
      filter: border ? undefined : 'drop-shadow(0 28px 56px rgba(0,0,0,0.68))',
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
