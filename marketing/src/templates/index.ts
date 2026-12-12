// The template registry: the composition that draws each template.
import type React from 'react';
import { Ad30 } from './Ad30';
import { Hire20 } from './Hire20';
import { Feature15 } from './Feature15';
import { Poster } from './Poster';

export const COMPONENTS: Record<string, React.FC<any>> = { ad30: Ad30, hire20: Hire20, feature15: Feature15, static: Poster };
