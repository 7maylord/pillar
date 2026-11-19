import {dirname,resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const CONTRACTS_DIR = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const REPO_ROOT = resolve(CONTRACTS_DIR, '..');
