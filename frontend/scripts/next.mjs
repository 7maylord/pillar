import {existsSync} from 'node:fs';
if(existsSync('.env.frontend'))process.loadEnvFile('.env.frontend');
await import('next/dist/bin/next');
