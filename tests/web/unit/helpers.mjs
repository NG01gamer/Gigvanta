// Shared helpers for the unit tests: the site's own strings.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const SITE = fileURLToPath(new URL('../../../website/', import.meta.url));
export const loadStrings = (lang) => JSON.parse(readFileSync(join(SITE, 'i18n', `${lang}.json`), 'utf8'));
