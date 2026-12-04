import React from 'react'
import { Composition } from 'remotion'
import { LAUNCH_FRAMES, Launch } from './Launch'
import { WALK_FRAMES, Walkthrough } from './Walkthrough'
import { FPS } from './theme'

export const RemotionRoot: React.FC = () => (
  <>
    <Composition
      id="Launch"
      component={Launch}
      defaultProps={{ bgVariant: 'website' as const, barVariant: 'hover-switch' as const }}
      durationInFrames={LAUNCH_FRAMES}
      fps={FPS}
      width={1920}
      height={1080}
    />
    <Composition
      id="Walkthrough"
      component={Walkthrough}
      defaultProps={{ bgVariant: 'website' as const }}
      durationInFrames={WALK_FRAMES}
      fps={FPS}
      width={1920}
      height={1080}
    />
  </>
)
