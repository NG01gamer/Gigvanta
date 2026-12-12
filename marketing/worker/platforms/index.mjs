// The platform connectors, by the platform names the database uses.
// Each has publish(), metrics() and verify(), and returns {skipped: 'not_connected'}
// when its secrets are not set: it never pretends to have posted.
import * as youtube from './youtube.mjs';
import * as tiktok from './tiktok.mjs';
import { facebook, instagram } from './meta.mjs';

export const CONNECTORS = { tiktok, instagram, youtube, facebook };
