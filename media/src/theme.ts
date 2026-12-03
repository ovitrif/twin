import { loadFont as loadSans } from '@remotion/google-fonts/Inter'
import { loadFont as loadMono } from '@remotion/google-fonts/JetBrainsMono'

export const sans = loadSans('normal', { weights: ['400', '500', '600', '700', '800'], subsets: ['latin'] }).fontFamily
export const mono = loadMono('normal', { weights: ['400', '500', '600'], subsets: ['latin'] }).fontFamily

export const FPS = 30

export const c = {
  bg: '#0b0c0e',
  surface: '#131315',
  panel: '#1a1a1d',
  green: '#3ddc84',
  cyan: '#5ec8f0',
  blue: '#4da3ff',
  red: '#ff453a',
  text: '#f2f3f5',
  muted: '#9fa2aa',
  dim: '#6c7079',
  line: 'rgba(255,255,255,0.09)',
}
