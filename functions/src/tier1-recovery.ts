import { getMessaging, type TokenMessage } from 'firebase-admin/messaging';
import { createHash } from 'node:crypto';
import type { DocumentData, Firestore } from 'firebase-admin/firestore';
import { HttpsError } from 'firebase-functions/v2/https';
import { createTier1Handler, validateTier1Photo } from './tier1-callable';
import { createCorrectionLimiter } from './tier1-correction';
import { createShareHandler, sharedCollection } from './tier1-share';

const collection = 'tier1Recovery';
const day = 24 * 60 * 60 * 1000;
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const allowRequest = createCorrectionLimiter({maxRequests: 90});

const allowAlert = createCorrectionLimiter();
type SendAlert = (message: TokenMessage) => Promise<unknown>;
const maxAlertName = 80;
const whitespace = /\s/;

function alertName(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined;
  const parts: string[] = [];
  for (const char of value) {
    const code = char.codePointAt(0) ?? 0;
    const control = code < 0x20 || (code >= 0x7f && code <= 0x9f);
    if (control || whitespace.test(char)) {
      if (parts.length && parts[parts.length - 1] !== ' ') parts.push(' ');
      continue;
    }
    parts.push(char);
  }
  const name = parts.join('').trim();
  if (!name) return undefined;
  if (name.length <= maxAlertName) return name;
  let end = maxAlertName;
  const last = name.charCodeAt(end - 1);
  if (last >= 0xd800 && last <= 0xdbff) end--;
  return name.slice(0, end).trimEnd();
}

function alertKcal(value: unknown): string | undefined {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
    return undefined;
  }
  return String(Math.round(value));
}

/** Optional ready-alert details. Never throws into the recovery path. */
function readyAlertData(estimate: unknown): Record<string, string> {
  try {
    if (!estimate || typeof estimate !== 'object') return {};
    const {mealName, totals} = estimate as {
      mealName?: unknown;
      totals?: unknown;
    };
    const data: Record<string, string> = {};
    const name = alertName(mealName);
    if (name) data.name = name;
    const kcal = totals && typeof totals === 'object'
      ? (totals as {kcal?: unknown}).kcal : undefined;
    const rounded = alertKcal(kcal);
    if (rounded) data.kcal = rounded;
    return data;
  } catch {
    return {};
  }
}

async function notify(token: unknown, attemptId: string,
  kind: 'tier1_ready' | 'tier1_failed', send: SendAlert,
  details: Record<string, string> = {}) {
  if (typeof token !== 'string' || !/^[A-Za-z0-9_:-]{32,4096}$/.test(token)) return;
  if (!allowAlert(createHash('sha256').update(token).digest('hex'))) return;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    await Promise.race([
      send({
        token,
        android: {priority: 'high', ttl: 300000},
        data: {kind, attemptId, ...details},
      }),
      new Promise<void>(resolve => {timer = setTimeout(resolve, 2000);}),
    ]);
  } catch {
    // Messaging errors can contain registration tokens. Recovery is independent.
  } finally {
    clearTimeout(timer);
  }
}

function response(record: DocumentData | undefined, now: number) {
  if (!record) return {state: 'missing'};
  if (now >= record.expiresAt) return {state: 'expired'};
  if (record.state === 'ready') return {state: 'ready', estimate: JSON.parse(record.result)};
  if (record.state === 'failed') {
    return {state: 'failed', category: record.category, reference: record.reference};
  }
  // The callable's runtime limit is 60s. A lost worker must not trigger a second inference.
  return {state: now >= record.startedAt + 120000 ? 'failed' : 'processing'};
}

export function createRecoveryHandler(
  db: Firestore, infer?: Parameters<typeof createTier1Handler>[0], now = Date.now,
  send: SendAlert = message => getMessaging().send(message),
) {
  const analyze = createTier1Handler(infer);
  const share = createShareHandler(db, now);
  return async (request: {auth?: {uid: string} | null; data: unknown}) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
    const data = request.data as Record<string, unknown> | null;
    if (data?.action === 'share' || data?.action === 'unshare') {
      if (!allowRequest(uid)) throw new HttpsError('resource-exhausted', 'Check again later.');
      return share(uid, data);
    }
    const id = data?.attemptId;
    if (typeof id !== 'string' || !uuid.test(id) ||
        (data?.action !== 'submit' && data?.action !== 'status')) {
      throw new HttpsError('invalid-argument', 'Invalid estimate request.');
    }
    if (!allowRequest(uid)) throw new HttpsError('resource-exhausted', 'Check again later.');
    const key = createHash('sha256').update(JSON.stringify([uid, id])).digest('hex');
    const ref = db.collection(collection).doc(key);
    if (data.action === 'status') return response((await ref.get()).data(), now());

    validateTier1Photo(data);
    // Only the transaction winner may call the model. Never run it inside a
    // transaction callback, which Firestore can execute multiple times.
    const previous = await db.runTransaction(async tx => {
      const snap = await tx.get(ref);
      if (snap.exists) return snap.data();
      const startedAt = now();
      tx.create(ref, {startedAt, expiresAt: startedAt + day, state: 'processing'});
      return undefined;
    });
    if (previous) return response(previous, now());

    let estimate;
    try {
      estimate = await analyze(request);
    } catch (error) {
      const details = error instanceof HttpsError ? error.details as Record<string, unknown> | null : null;
      const failure = {
        state: 'failed',
        category: details?.failureCategory === 'no_food' ? 'no_food' : 'service',
        reference: typeof details?.reference === 'string' && uuid.test(details.reference)
          ? details.reference : null,
      };
      await ref.update(failure);
      await notify(data.alertToken, id, 'tier1_failed', send);
      return failure;
    }
    // Keep only the validated result, never the request, photo or provider error.
    await ref.update({state: 'ready', result: JSON.stringify(estimate)});
    await notify(data.alertToken, id, 'tier1_ready', send,
      readyAlertData(estimate));
    return {state: 'ready', estimate};
  };
}

export async function purgeExpired(db: Firestore, now: number) {
  const expired = db.collection(collection).where('expiresAt', '<=', now).limit(400);
  for (;;) {
    const page = await expired.get();
    if (page.empty) break;
    const batch = db.batch();
    for (const doc of page.docs) batch.delete(doc.ref, {lastUpdateTime: doc.updateTime});
    await batch.commit();
    if (page.size < 400) break;
  }
  // Shared meal photos are large, so purge them in smaller batches.
  const sharedExpired = db.collection(sharedCollection).where('expiresAt', '<=', now).select().limit(100);
  for (;;) {
    const page = await sharedExpired.get();
    if (page.empty) break;
    const batch = db.batch();
    for (const doc of page.docs) batch.delete(doc.ref, {lastUpdateTime: doc.updateTime});
    await batch.commit();
    if (page.size < 100) break;
  }
}
