#!/usr/bin/env node
/* global Buffer, console, process */
import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { chmod, mkdir, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { applicationDefault, initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';

const PROJECT_ID = 'calorix-xurschnell';
const COLLECTION = 'tier1Shared';
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const usage = 'Use --out DIR';

export function parseArgs(argv) {
  let out;
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--out') {
      if (out !== undefined || i + 1 >= argv.length || !argv[i + 1]) throw new Error(usage);
      out = argv[++i];
    } else if (arg.startsWith('--out=')) {
      if (out !== undefined || arg.length === '--out='.length) throw new Error(usage);
      out = arg.slice('--out='.length);
    } else {
      throw new Error(usage);
    }
  }
  if (!out) throw new Error(usage);
  return path.resolve(out);
}

function nearestExisting(target) {
  let current = target;
  while (!existsSync(current)) {
    const parent = path.dirname(current);
    if (parent === current) break;
    current = parent;
  }
  return current;
}

export function assertSafeOutputDir(dir) {
  let top;
  try {
    top = execFileSync('git', ['-C', nearestExisting(dir), 'rev-parse', '--show-toplevel'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
  } catch {
    return;
  }
  if (!top) return;
  const relative = path.relative(path.resolve(top), dir);
  const inside = relative === '' ||
    (!path.isAbsolute(relative) && relative !== '..' && !relative.startsWith(`..${path.sep}`));
  if (inside) {
    const gitPath = relative === '' ? '.' : relative.split(path.sep).join('/');
    let ignored = false;
    try {
      execFileSync('git', ['-C', top, 'check-ignore', '-q', '--', gitPath], {
        stdio: 'ignore',
      });
      ignored = true;
    } catch {
      ignored = false;
    }
    if (!ignored) {
      throw new Error('Refusing --out inside a git work tree unless it is ignored');
    }
  }
}

function toBuffer(value) {
  if (Buffer.isBuffer(value)) return value;
  if (value instanceof Uint8Array) return Buffer.from(value);
  if (value && typeof value.toBuffer === 'function') return value.toBuffer();
  throw new Error('Shared meal is missing its photo');
}

async function run(db, out) {
  const snapshot = await db.collection(COLLECTION).where('expiresAt', '>', Date.now()).get();
  await mkdir(out, {recursive: true, mode: 0o700});
  await chmod(out, 0o700);
  let meals = 0;
  let photos = 0;
  for (const doc of snapshot.docs) {
    const data = doc.data();
    const mealId = data.mealId;
    const meal = data.meal;
    if (typeof mealId !== 'string' || !uuid.test(mealId)) {
      throw new Error('Invalid shared meal document');
    }
    if (typeof meal !== 'string') {
      throw new Error('Invalid shared meal document');
    }
    try {
      const parsed = JSON.parse(meal);
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        throw new Error('Invalid shared meal document');
      }
    } catch {
      throw new Error('Invalid shared meal document');
    }
    const photo = toBuffer(data.photo);
    const dir = path.join(out, mealId);
    await mkdir(dir, {recursive: true, mode: 0o700});
    await chmod(dir, 0o700);
    const mealFile = path.join(dir, 'meal.json');
    const photoFile = path.join(dir, 'photo.jpg');
    await writeFile(mealFile, meal, {mode: 0o600});
    await chmod(mealFile, 0o600);
    await writeFile(photoFile, photo, {mode: 0o600});
    await chmod(photoFile, 0o600);
    meals += 1;
    photos += 1;
  }
  return {meals, photos};
}

async function main(argv = process.argv.slice(2)) {
  const out = parseArgs(argv);
  assertSafeOutputDir(out);
  const app = initializeApp({
    credential: applicationDefault(),
    projectId: PROJECT_ID,
  });
  const db = getFirestore(app);
  const counts = await run(db, out);
  console.log(JSON.stringify(counts));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => {
    console.error(error instanceof Error ? error.message : 'Failed to pull shared meals');
    process.exitCode = 1;
  });
}
