import { createHash } from 'node:crypto';
import type { DocumentData, Firestore } from 'firebase-admin/firestore';
import { HttpsError } from 'firebase-functions/v2/https';

export const sharedCollection = 'tier1Shared';
const day = 24 * 60 * 60 * 1000;
const retentionMs = 90 * day;
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const maxMealBytes = 200000;
// Together with the meal text this must stay below Firestore's 1 MiB per document.
const maxPhotoBytes = 800000;
const maxPhotoBase64Length = Math.ceil(maxPhotoBytes / 3) * 4;

function digest(value: unknown): string {
  return createHash('sha256').update(JSON.stringify(value)).digest('hex');
}

export function shareDocumentId(uid: string, mealId: string): string {
  return digest([uid, 'share', mealId]);
}

export function shareOwner(uid: string): string {
  return digest([uid, 'owner']);
}

function invalid(message: string): never {
  throw new HttpsError('invalid-argument', message);
}

function hasOnlyKeys(data: Record<string, unknown>, allowed: readonly string[]): boolean {
  return Object.keys(data).every(key => allowed.includes(key));
}

function validatePhoto(encoded: unknown): string {
  if (typeof encoded !== 'string' || encoded.length > maxPhotoBase64Length ||
      encoded.length % 4 !== 0 || !/^[A-Za-z0-9+/]*={0,2}$/.test(encoded)) {
    invalid('Invalid JPEG photo.');
  }
  const bytes = Buffer.from(encoded, 'base64');
  if (bytes.toString('base64') !== encoded || bytes.length < 8 || bytes.length > maxPhotoBytes ||
      bytes[0] !== 255 || bytes[1] !== 216 || bytes[2] !== 255 ||
      bytes[bytes.length - 2] !== 255 || bytes[bytes.length - 1] !== 217) {
    invalid('Invalid JPEG photo.');
  }
  return encoded;
}

function validateMeal(meal: unknown, mealId: string): string {
  if (typeof meal !== 'string' || Buffer.byteLength(meal, 'utf8') > maxMealBytes) {
    invalid('Invalid shared meal.');
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(meal);
  } catch {
    invalid('Invalid shared meal.');
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    invalid('Invalid shared meal.');
  }
  const record = parsed as Record<string, unknown>;
  if (record.id !== mealId || Object.prototype.hasOwnProperty.call(record, 'photoPath')) {
    invalid('Invalid shared meal.');
  }
  return meal;
}

async function unshare(db: Firestore, uid: string, request: Record<string, unknown>): Promise<object> {
  if (!hasOnlyKeys(request, ['action', 'mealId', 'all'])) {
    invalid('Invalid unshare request.');
  }
  if (Object.prototype.hasOwnProperty.call(request, 'all')) {
    if (request.all !== true || Object.prototype.hasOwnProperty.call(request, 'mealId')) {
      invalid('Invalid unshare request.');
    }
    const owner = shareOwner(uid);
    for (;;) {
      const page = await db.collection(sharedCollection)
        .where('owner', '==', owner).select().limit(100).get();
      if (page.empty) break;
      const batch = db.batch();
      for (const doc of page.docs) batch.delete(doc.ref);
      await batch.commit();
      if (page.size < 100) break;
    }
    return {state: 'removed'};
  }
  if (typeof request.mealId !== 'string' || !uuid.test(request.mealId)) {
    invalid('Invalid unshare request.');
  }
  await db.collection(sharedCollection).doc(shareDocumentId(uid, request.mealId)).delete();
  return {state: 'removed'};
}

export function createShareHandler(db: Firestore, now = Date.now) {
  return async (uid: string, data: unknown): Promise<object> => {
    if (!data || typeof data !== 'object' || Array.isArray(data)) {
      invalid('Invalid share request.');
    }
    const request = data as Record<string, unknown>;
    if (request.action === 'unshare') return unshare(db, uid, request);
    if (request.action !== 'share') invalid('Invalid share request.');
    if (request.shareConsent !== 'share-v1') {
      throw new HttpsError('permission-denied', 'Confirm sharing meals first.');
    }
    if (!hasOnlyKeys(request,
      ['action', 'shareConsent', 'mealId', 'revision', 'meal', 'imageBase64'])) {
      invalid('Invalid share request.');
    }
    const { mealId, revision } = request;
    if (typeof mealId !== 'string' || !uuid.test(mealId)) {
      invalid('Invalid shared meal ID.');
    }
    if (typeof revision !== 'number' || !Number.isSafeInteger(revision) || revision < 1) {
      invalid('Invalid shared meal revision.');
    }
    const meal = validateMeal(request.meal, mealId);
    const photo = request.imageBase64 === undefined ? undefined : validatePhoto(request.imageBase64);
    const ref = db.collection(sharedCollection).doc(shareDocumentId(uid, mealId));
    let result: object = {state: 'shared'};
    await db.runTransaction(async tx => {
      const snap = await tx.get(ref);
      if (!snap.exists) {
        if (photo === undefined) {
          result = {state: 'photo_needed'};
          return;
        }
        const sharedAt = now();
        tx.set(ref, {
          owner: shareOwner(uid),
          mealId,
          revision,
          meal,
          photo: Buffer.from(photo, 'base64'),
          sharedAt,
          expiresAt: sharedAt + retentionMs,
        });
        return;
      }
      const existing = snap.data() as DocumentData;
      const existingRevision = existing.revision;
      if (typeof existingRevision === 'number' && existingRevision >= revision) {
        return;
      }
      const update: Record<string, unknown> = {meal, revision};
      if (existing.photo === undefined) {
        if (photo === undefined) {
          result = {state: 'photo_needed'};
          return;
        }
        update.photo = Buffer.from(photo, 'base64');
      }
      tx.update(ref, update);
    });
    return result;
  };
}
