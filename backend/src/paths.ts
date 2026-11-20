import {dirname,resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

/** Repository root, regardless of whether scripts run from root or backend/. */
export const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '../..');

export const fromRoot = (path: string) => resolve(REPO_ROOT, path);
