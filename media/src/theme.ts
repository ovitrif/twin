import { loadFont as loadSans } from '@remotion/google-fonts/Inter'
import { loadFont as loadMono } from '@remotion/google-fonts/JetBrainsMono'

export const sans = loadSans('normal', { weights: ['400', '500', '600', '700', '800'], subsets: ['latin'] }).fontFamily
export const mono = loadMono('normal', { weights: ['400', '500', '600'], subsets: ['latin'] }).fontFamily

export const FPS = 30

// Exact Twin website palette (ovitrif.com/apps/twin/) with bright translucent white secondary copy
export const c = {
  bg: '#131315',
  surface: 'linear-gradient(180deg, #2a2a2c 0%, #1f1f21 60%, #1b1b1d 100%)',
  panel: '#1b1b1d',
  bar: 'rgba(28, 28, 31, 0.92)',
  green: '#3ddc84',
  cyan: '#5ec8f0',
  // Strictly two Twin brand colors (emerald green -> cyan) on a crisp oblique angle
  headingGradient: 'linear-gradient(115deg, #3ddc84 0%, #5ec8f0 100%)',
  text: '#ffffff',
  muted: 'rgba(255, 255, 255, 0.80)',
  dim: 'rgba(255, 255, 255, 0.66)',
  line: 'rgba(255, 255, 255, 0.14)',
}
